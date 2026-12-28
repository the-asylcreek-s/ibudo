package remotegithub

import (
	"context"
	"encoding/json"
	"strconv"
	"strings"
	"sync"

	"ibudo-remote/internal/remotegit"
)

const (
	maximumChecksBatch     = 30
	checksBatchChunk       = 8
	checksBatchConcurrency = 4
)

// checkContexts selects the head ref's object ID, the merge state and the pull request's check
// rollup, one page. Only the paged read asks for links.
// The head comes from headRefOid: PullRequest.commits has no documented order, so its last
// node is not guaranteed to be the head.
func checkContexts(paged bool) string {
	after, details, target := "", "", ""
	if paged {
		after, details, target = ",after:$cursor", " detailsUrl", " targetUrl"
	}
	return `headRefOid mergeStateStatus statusCheckRollup {
		contexts(first:100` + after + `) { pageInfo { hasNextPage endCursor } nodes {
			__typename
			... on CheckRun { name status conclusion startedAt` + details + ` checkSuite { workflowRun { event workflow { name } } } }
			... on StatusContext { context state` + target + ` }
		} }
	}`
}

func validChecksNumbers(numbers []int32) bool {
	if len(numbers) == 0 || len(numbers) > maximumChecksBatch {
		return false
	}
	seen := map[int32]bool{}
	for _, number := range numbers {
		if number <= 0 || seen[number] {
			return false
		}
		seen[number] = true
	}
	return true
}

// readChecksBatch reads page one of every pull request's checks, checksBatchChunk pull
// requests per aliased query and checksBatchConcurrency queries at once. Data maps each
// number to its pull request, or to null where it could not be read on its own either.
// Paging on is left to the caller, through github.pr.checks with the reported cursor.
func (s *Service) readChecksBatch(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, numbers []int32, result *ReadResult) string {
	var chunks [][]int32
	for start := 0; start < len(numbers); start += checksBatchChunk {
		chunks = append(chunks, numbers[start:min(start+checksBatchChunk, len(numbers))])
	}
	var mu sync.Mutex
	pulls := map[string]json.RawMessage{}
	failed := ""
	runBounded(len(chunks), func(i int) {
		found, code := s.readCheckChunk(ctx, w, repo, chunks[i])
		mu.Lock()
		defer mu.Unlock()
		if code != "" && failed == "" {
			failed = code
		}
		for number, pull := range found {
			pulls[strconv.Itoa(int(number))] = pull
		}
	})
	if failed != "" {
		return failed
	}
	result.Data, _ = json.Marshal(map[string]any{"pullRequests": pulls})
	return ""
}

func runBounded(count int, run func(int)) {
	var group sync.WaitGroup
	slots := make(chan struct{}, checksBatchConcurrency)
	for i := range count {
		slots <- struct{}{}
		group.Add(1)
		go func() {
			defer group.Done()
			defer func() { <-slots }()
			run(i)
		}()
	}
	group.Wait()
}

// readCheckChunk reads one aliased query. One unreadable pull request (for example a
// deleted one) fails the whole document, so a chunk that fails that way is read pull
// request by pull request instead, and only the unreadable ones come back null.
func (s *Service) readCheckChunk(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, numbers []int32) (map[int32]json.RawMessage, string) {
	if len(numbers) > 1 {
		var definitions, selection strings.Builder
		variables := map[string]any{}
		for i, number := range numbers {
			definitions.WriteString(",$n" + strconv.Itoa(i) + ":Int!")
			selection.WriteString("p" + strconv.Itoa(i) + ":pullRequest(number:$n" + strconv.Itoa(i) + ") { " + checkContexts(false) + " }\n")
			variables["n"+strconv.Itoa(i)] = number
		}
		var data struct{ Repository map[string]json.RawMessage }
		switch code := s.graphQLRead(ctx, w, repo, definitions.String(), "", selection.String(), variables, &data); code {
		case "":
			found := map[int32]json.RawMessage{}
			for i, number := range numbers {
				found[number] = orNull(data.Repository["p"+strconv.Itoa(i)])
			}
			return found, ""
		case "malformedOutput", "responseTooLarge":
		default:
			return nil, code
		}
	}
	var mu sync.Mutex
	found := map[int32]json.RawMessage{}
	failed := ""
	runBounded(len(numbers), func(i int) {
		pull, code := s.readCheckPage(ctx, w, repo, numbers[i])
		mu.Lock()
		defer mu.Unlock()
		switch code {
		case "":
			found[numbers[i]] = pull
		case "malformedOutput":
			found[numbers[i]] = json.RawMessage(`null`)
		default:
			if failed == "" {
				failed = code
			}
		}
	})
	return found, failed
}

func (s *Service) readCheckPage(ctx context.Context, w *workflow, repo remotegit.GitHubRepository, number int32) (json.RawMessage, string) {
	var data struct {
		Repository struct{ PullRequest json.RawMessage }
	}
	code := s.graphQLRead(ctx, w, repo, ",$number:Int!", "", "pullRequest(number:$number) { "+checkContexts(false)+" }",
		map[string]any{"number": number}, &data)
	if code != "" {
		return nil, code
	}
	return orNull(data.Repository.PullRequest), ""
}

func orNull(raw json.RawMessage) json.RawMessage {
	if len(raw) == 0 {
		return json.RawMessage(`null`)
	}
	return raw
}
