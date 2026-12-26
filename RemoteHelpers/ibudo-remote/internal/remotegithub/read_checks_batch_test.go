package remotegithub

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"testing"
)

type checksServer struct {
	mu        sync.Mutex
	queries   [][]int // pull request numbers asked for by each GraphQL request
	documents []string
	missing   map[int]bool
	nextPage  map[int]bool
	status    int
}

func (c *checksServer) serve(t *testing.T) func(*http.Request) (*http.Response, error) {
	return func(r *http.Request) (*http.Response, error) {
		var input struct {
			Query     string
			Variables map[string]any
		}
		if err := json.NewDecoder(r.Body).Decode(&input); err != nil {
			t.Error(err)
		}
		c.mu.Lock()
		defer c.mu.Unlock()
		c.documents = append(c.documents, input.Query)
		var asked []int
		var aliases []string
		for _, match := range regexp.MustCompile(`(\w+):pullRequest\(number:\$(\w+)\)`).FindAllStringSubmatch(input.Query, -1) {
			aliases = append(aliases, match[1])
			asked = append(asked, int(input.Variables[match[2]].(float64)))
		}
		if len(aliases) == 0 && strings.Contains(input.Query, "pullRequest(number:$number)") {
			aliases, asked = []string{"pullRequest"}, []int{int(input.Variables["number"].(float64))}
		}
		c.queries = append(c.queries, asked)
		if c.status != 0 {
			return &http.Response{StatusCode: c.status, Body: io.NopCloser(strings.NewReader(""))}, nil
		}
		fields := []string{`"nameWithOwner":"test/base"`}
		errors := ""
		for i, alias := range aliases {
			number := asked[i]
			if c.missing[number] {
				fields = append(fields, `"`+alias+`":null`)
				errors = `,"errors":[{"type":"NOT_FOUND","message":"Could not resolve to a PullRequest"}]`
				continue
			}
			next := "false"
			if c.nextPage[number] {
				next = "true"
			}
			fields = append(fields, `"`+alias+`":{"headRefOid":"`+strings.Repeat("a", 40)+`","statusCheckRollup":{"contexts":{"pageInfo":{"hasNextPage":`+next+`,"endCursor":"c`+strconv.Itoa(number)+`"},"nodes":[]}}}`)
		}
		body := `{"data":{"repository":{` + strings.Join(fields, ",") + `}}` + errors + `}`
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader(body))}, nil
	}
}

func checksFixture(t *testing.T) (*Service, ReadRequest, *checksServer) {
	t.Helper()
	s, binding, _ := readFixture(t)
	server := &checksServer{missing: map[int]bool{}, nextPage: map[int]bool{}}
	s.transport = func(map[string]string, string) (*http.Transport, error) {
		transport := &http.Transport{}
		transport.RegisterProtocol("https", recordingGitHub(server.serve(t)))
		return transport, nil
	}
	return s, ReadRequest{Root: binding.Root, Repository: binding.Repository}, server
}

func checksNumbers(count int) []int32 {
	numbers := make([]int32, count)
	for i := range numbers {
		numbers[i] = int32(i + 1)
	}
	return numbers
}

func readBatch(t *testing.T, s *Service, request ReadRequest) (map[string]json.RawMessage, string) {
	t.Helper()
	result, code := s.Read(context.Background(), "github.pr.checksBatch", request)
	if code != "" {
		return nil, code
	}
	var data struct{ PullRequests map[string]json.RawMessage }
	if err := json.Unmarshal(result.Data, &data); err != nil {
		t.Fatal(err)
	}
	return data.PullRequests, ""
}

func TestChecksBatchReadsThirtyPullRequestsInFourRequests(t *testing.T) {
	t.Parallel()
	s, request, server := checksFixture(t)
	server.nextPage[7] = true
	request.Numbers = checksNumbers(30)
	pulls, code := readBatch(t, s, request)
	if code != "" || len(pulls) != 30 {
		t.Fatalf("code=%q pulls=%d", code, len(pulls))
	}
	if len(server.queries) != 4 {
		t.Fatalf("GraphQL requests = %d, want 4", len(server.queries))
	}
	for _, asked := range server.queries {
		if len(asked) > checksBatchChunk {
			t.Fatalf("request asked for %d pull requests", len(asked))
		}
	}
	if !strings.Contains(string(pulls["7"]), `"hasNextPage":true`) || !strings.Contains(string(pulls["7"]), `"endCursor":"c7"`) ||
		!strings.Contains(string(pulls["8"]), `"hasNextPage":false`) {
		t.Fatalf("page info lost: %s / %s", pulls["7"], pulls["8"])
	}
}

func TestChecksBatchReadsOnlyTheUnreadablePullRequestsIndividually(t *testing.T) {
	t.Parallel()
	s, request, server := checksFixture(t)
	server.missing[3] = true
	request.Numbers = checksNumbers(5)
	pulls, code := readBatch(t, s, request)
	if code != "" || len(pulls) != 5 || string(pulls["3"]) != "null" || !strings.Contains(string(pulls["4"]), "headRefOid") {
		t.Fatalf("code=%q pulls=%v", code, pulls)
	}
	if len(server.queries) != 1+5 {
		t.Fatalf("GraphQL requests = %d, want the batch plus one per pull request", len(server.queries))
	}
}

func TestChecksBatchFailsWholeWhenGitHubRejects(t *testing.T) {
	t.Parallel()
	s, request, server := checksFixture(t)
	server.status = 401
	request.Numbers = checksNumbers(14)
	if _, code := readBatch(t, s, request); code != "authenticationRequired" {
		t.Fatalf("code = %q", code)
	}
}

// GitHub's merge state is slow to compute, so the rows leave it out. The checks carry it
// instead, and the owner's merge guard reads it for itself.
func TestMergeStateIsReadWithChecksAndByTheMergeGuardButNotWithRows(t *testing.T) {
	t.Parallel()
	s, request, server := checksFixture(t)
	ctx := context.Background()
	document := func(read func()) string {
		server.documents = nil
		read()
		if len(server.documents) != 1 {
			t.Fatalf("GraphQL requests = %d, want 1", len(server.documents))
		}
		return server.documents[0]
	}
	typed := func(method string, input ReadRequest) string {
		return document(func() {
			if _, code := s.Read(ctx, method, input); code != "" {
				t.Fatalf("%s: %q", method, code)
			}
		})
	}
	single := request
	single.Number = 7
	list := request
	list.Filter, list.Selection = "open", "repository"
	batch := request
	batch.Numbers = []int32{1, 2}
	for name, query := range map[string]string{
		"list": typed("github.pr.list", list), "detail": typed("github.pr.detail", single),
	} {
		if strings.Contains(query, "mergeStateStatus") || !strings.Contains(query, "latestOpinionatedReviews") {
			t.Errorf("%s query: %s", name, query)
		}
	}
	for method, want := range map[string]struct {
		input ReadRequest
		links bool
	}{
		"github.pr.checks": {single, true}, "github.pr.checksBatch": {batch, false}, "github.pr.statusDetail": {single, true},
	} {
		query := typed(method, want.input)
		if !strings.Contains(query, "mergeStateStatus") || strings.Contains(query, "detailsUrl") != want.links ||
			strings.Contains(query, "targetUrl") != want.links {
			t.Errorf("%s query: %s", method, query)
		}
	}
	if query := typed("github.pr.statusDetail", single); !strings.Contains(query, "reviewRequests") || !strings.Contains(query, "totalCount") {
		t.Errorf("status detail query: %s", query)
	}
	checkout, code := s.OpenMutationCheckout(ctx, request.Repository, request.Root)
	if code != "" {
		t.Fatal(code)
	}
	if query := document(func() { checkout.PullRequest(ctx, 7) }); !strings.Contains(query, "mergeStateStatus") {
		t.Errorf("merge guard query: %s", query)
	}
}

func TestChecksBatchRejectsInvalidNumbers(t *testing.T) {
	t.Parallel()
	s, request, server := checksFixture(t)
	for name, numbers := range map[string][]int32{
		"empty": nil, "too many": checksNumbers(maximumChecksBatch + 1), "zero": {0, 1}, "negative": {-3}, "duplicate": {4, 4},
	} {
		request.Numbers = numbers
		if _, code := readBatch(t, s, request); code != "invalid_request" {
			t.Errorf("%s: code = %q", name, code)
		}
	}
	request.Numbers = []int32{1}
	for _, method := range []string{"github.pr.detail", "github.pr.checks", "github.pr.list"} {
		if _, code := s.Read(context.Background(), method, request); code != "invalid_request" {
			t.Errorf("%s accepted numbers: %q", method, code)
		}
	}
	request.Numbers, request.Number = []int32{1}, 2
	if _, code := readBatch(t, s, request); code != "invalid_request" {
		t.Errorf("batch with number: %q", code)
	}
	if len(server.queries) != 0 {
		t.Fatalf("invalid requests reached GitHub: %d", len(server.queries))
	}
}
