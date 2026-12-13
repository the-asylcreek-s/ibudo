package files

import (
	"encoding/json"
	"strings"
	"testing"

	"ibudo-terminal-server/internal/hostapi"
)

func readAllPages(t *testing.T, token string, count int, owner hostapi.Identity) [][]string {
	t.Helper()
	var pages [][]string
	for page := 0; page < count; page++ {
		data, code := Page(token, "/fixture", page, owner)
		if code != "" {
			t.Fatalf("page %d: %s", page, code)
		}
		if len(data) > hostapi.PayloadLimit/2 {
			t.Fatalf("page %d is %d bytes, over the budget", page, len(data))
		}
		var values []string
		if err := json.Unmarshal(data, &values); err != nil {
			t.Fatal(err)
		}
		pages = append(pages, values)
	}
	return pages
}

func TestStorePagesHoldsTwoThousandAndFortyEightRecordsPerPage(t *testing.T) {
	owner := hostapi.Identity{ServerID: "owner", Epoch: "epoch"}
	values := make([]string, 5000)
	for i := range values {
		values[i] = "/fixture/file"
	}
	token, count, code := StorePages(values, "/fixture", owner)
	if code != "" || count != 3 {
		t.Fatalf("pages = %d (%s), want 3", count, code)
	}
	pages := readAllPages(t, token, count, owner)
	if len(pages[0]) != PageRecords || len(pages[1]) != PageRecords || len(pages[2]) != 5000-2*PageRecords {
		t.Fatalf("page sizes %d %d %d", len(pages[0]), len(pages[1]), len(pages[2]))
	}
}

func TestStorePagesSplitsPagesOfLongPathsUnderTheByteBudget(t *testing.T) {
	owner := hostapi.Identity{ServerID: "owner", Epoch: "epoch"}
	long := "/fixture/" + strings.Repeat("d", 4000)
	values := make([]string, PageRecords)
	for i := range values {
		values[i] = long
	}
	token, count, code := StorePages(values, "/fixture", owner)
	if code != "" || count < 2 {
		t.Fatalf("pages = %d (%s), want the page split", count, code)
	}
	total := 0
	for _, page := range readAllPages(t, token, count, owner) {
		total += len(page)
	}
	if total != len(values) {
		t.Fatalf("%d values came back, want %d", total, len(values))
	}
}
