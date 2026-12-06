package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strconv"
	"strings"
	"testing"
	"time"
)

var layoutTestNow = time.Date(2027, 1, 15, 9, 0, 0, 123, time.UTC)

const (
	layoutTestNowStamp   = "2027-01-15T09:00:00Z"
	layoutTestOldStamp   = "2027-01-15T08:10:00Z"
	layoutTestFixtureDir = "testdata/layout"
)

func layoutTestLeaf(id string) layoutNode { return layoutNode{Kind: layoutKindLeaf, SlotID: id} }

func layoutTestSplitNode(id, axis string, ratio float64, first, second layoutNode) layoutNode {
	return layoutNode{Kind: layoutKindSplit, Branch: &layoutBranch{
		Axis: axis, First: first, ID: id, Ratio: ratio, Second: second,
	}}
}

func layoutTestSlot(id string, panes ...string) layoutSlot {
	return layoutSlot{
		ContentIDs: panes, CreatedAt: "2027-01-15T08:00:00Z", ID: id, UpdatedAt: layoutTestOldStamp,
	}
}

func layoutTestPtr(s string) *string { return &s }

// layoutTestState is (H b1 0.5 (V b2 0.3 s1 s2) s3) with s1=p1,p2,p3 s2=p4 s3=p5, slot s2
// selected, p2 selected in s1 and p4 selected in s2.
func layoutTestState() layoutState {
	s1 := layoutTestSlot("s1", "p1", "p2", "p3")
	s1.SelectedContentID = layoutTestPtr("p2")
	s2 := layoutTestSlot("s2", "p4")
	s2.SelectedContentID = layoutTestPtr("p4")
	return layoutState{
		Root: layoutTestSplitNode("b1", layoutAxisHorizontal, 0.5,
			layoutTestSplitNode("b2", layoutAxisVertical, 0.3, layoutTestLeaf("s1"), layoutTestLeaf("s2")),
			layoutTestLeaf("s3")),
		SelectedSlotID: layoutTestPtr("s2"),
		SlotRecords:    []layoutSlot{s1, s2, layoutTestSlot("s3", "p5")},
		Version:        1,
	}
}

func layoutTestSingleLeaf() layoutState {
	return layoutState{
		Root:        layoutTestLeaf("s1"),
		SlotRecords: []layoutSlot{layoutTestSlot("s1", "p1")},
		Version:     1,
	}
}

func layoutTestShape(n layoutNode) string {
	if n.Branch == nil {
		return n.SlotID
	}
	b := n.Branch
	axis := map[string]string{layoutAxisHorizontal: "H", layoutAxisVertical: "V"}[b.Axis]
	return fmt.Sprintf("(%s %s %s %s %s)", axis, b.ID,
		strconv.FormatFloat(b.Ratio, 'g', -1, 64), layoutTestShape(b.First), layoutTestShape(b.Second))
}

func layoutTestDescribe(s *layoutState) string {
	var slots []string
	for _, slot := range s.SlotRecords {
		slots = append(slots, slot.ID+"="+strings.Join(slot.ContentIDs, ","))
	}
	return layoutTestShape(s.Root) + " | " + strings.Join(slots, " ")
}

func layoutTestRatios(n layoutNode, into map[string]float64) map[string]float64 {
	if into == nil {
		into = map[string]float64{}
	}
	if n.Branch != nil {
		into[n.Branch.ID] = n.Branch.Ratio
		layoutTestRatios(n.Branch.First, into)
		layoutTestRatios(n.Branch.Second, into)
	}
	return into
}

func layoutTestFixture(t *testing.T, name string) string {
	t.Helper()
	data, err := os.ReadFile(filepath.Join(layoutTestFixtureDir, name))
	if err != nil {
		t.Fatal(err)
	}
	return string(data)
}

func TestLayoutFixtureRoundTrip(t *testing.T) {
	files, err := filepath.Glob(filepath.Join(layoutTestFixtureDir, "*.json"))
	if err != nil || len(files) == 0 {
		t.Fatalf("no layout fixtures found: %v", err)
	}
	// Foundation's JSONSerialization spells doubles with 17 digits (1/3 as 0.33333333333333331,
	// 0.7 as 0.69999999999999996); JSONEncoder and Go use the shortest form. Those stored forms
	// are compared by decoded value. Everything else must be byte identical.
	semantic := map[string]bool{
		"nested-split.stored.json":     true,
		"multi-pane-slots.stored.json": true,
	}
	for _, file := range files {
		name := filepath.Base(file)
		t.Run(name, func(t *testing.T) {
			fixture := layoutTestFixture(t, name)
			decoded, err := decodeLayoutPayload(fixture)
			if err != nil {
				t.Fatal(err)
			}
			if err := decoded.LayoutState.validate(nil); err != nil {
				t.Fatal(err)
			}
			encoded, err := decoded.encode()
			if err != nil {
				t.Fatal(err)
			}
			if semantic[name] {
				again, err := decodeLayoutPayload(encoded)
				if err != nil || !reflect.DeepEqual(again, decoded) {
					t.Fatalf("re-encoded payload differs in value (err %v):\n%s\nfrom\n%s", err, encoded, fixture)
				}
			} else if encoded != fixture {
				t.Fatalf("re-encoded payload differs:\n%s\nwant\n%s", encoded, fixture)
			}

			var raw struct {
				LayoutState struct {
					Geometry json.RawMessage `json:"lastGeometrySnapshot"`
					Selected *string         `json:"selectedSlotID"`
				} `json:"layoutState"`
			}
			if err := json.Unmarshal([]byte(fixture), &raw); err != nil {
				t.Fatal(err)
			}
			if !bytes.Equal(decoded.LayoutState.LastGeometrySnapshot, raw.LayoutState.Geometry) {
				t.Fatalf("geometry bytes changed: %s want %s",
					decoded.LayoutState.LastGeometrySnapshot, raw.LayoutState.Geometry)
			}
			if !reflect.DeepEqual(decoded.LayoutState.SelectedSlotID, raw.LayoutState.Selected) {
				t.Fatalf("selectedSlotID changed")
			}
			if strings.HasSuffix(name, ".encoded.json") && name != "multi-pane-slots.encoded.json" &&
				(len(decoded.LayoutState.LastGeometrySnapshot) == 0 || decoded.LayoutState.SelectedSlotID == nil) {
				t.Fatal("per-Mac keys lost from the encoder form")
			}
		})
	}

	t.Run("explicit nulls decode", func(t *testing.T) {
		stored := layoutTestFixture(t, "single-leaf.stored.json")
		withNulls := strings.Replace(stored, `{"layoutState":{`,
			`{"layoutState":{"lastGeometrySnapshot":null,"selectedSlotID":null,`, 1)
		withNulls = strings.Replace(withNulls, `"id":"slot-1",`, `"id":"slot-1","selectedContentID":null,`, 1)
		decoded, err := decodeLayoutPayload(withNulls)
		if err != nil {
			t.Fatal(err)
		}
		if encoded, _ := decoded.encode(); encoded != stored {
			t.Fatalf("nulls were not dropped:\n%s", encoded)
		}
	})
}

func TestLayoutDecodeRejects(t *testing.T) {
	stored := layoutTestFixture(t, "single-leaf.stored.json")
	cases := []struct{ name, from, to string }{
		{"unknown top-level key", `{"layoutState":`, `{"bogus":1,"layoutState":`},
		{"unknown slot key", `"id":"slot-1",`, `"id":"slot-1","bogus":1,`},
		{"unknown kind", `"kind":"leaf"`, `"kind":"tab"`},
		{"leaf without slotID", `"root":{"kind":"leaf","slotID":"slot-1"}`, `"root":{"kind":"leaf"}`},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			if !strings.Contains(stored, c.from) {
				t.Fatalf("fixture lacks %s", c.from)
			}
			payload := strings.Replace(stored, c.from, c.to, 1)
			if _, err := decodeLayoutPayload(payload); err == nil {
				t.Fatalf("payload decoded: %s", payload)
			}
		})
	}
}

func TestLayoutValidate(t *testing.T) {
	cases := []struct {
		name       string
		tweak      func(s *layoutState)
		contentIDs []string
		want       string // "" means valid
	}{
		{name: "valid without a content set", tweak: func(*layoutState) {}},
		{
			name: "valid with a content set", tweak: func(*layoutState) {},
			contentIDs: []string{"p1", "p2", "p3", "p4", "p5", "extra"},
		},
		{name: "valid single leaf", tweak: func(s *layoutState) { *s = layoutTestSingleLeaf() }},
		{
			name:  "1 unsupported_version",
			tweak: func(s *layoutState) { s.Version = 2 }, want: "unsupported_version",
		},
		{
			name: "2 duplicate_slot_ids",
			tweak: func(s *layoutState) {
				s.Root = layoutTestSplitNode("b1", layoutAxisHorizontal, 0.5, layoutTestLeaf("s1"), layoutTestLeaf("s1"))
				s.SlotRecords = s.SlotRecords[:1]
			},
			want: "duplicate_slot_ids",
		},
		{
			name: "3 duplicate_slot_records",
			tweak: func(s *layoutState) {
				s.SlotRecords = append(s.SlotRecords, layoutTestSlot("s1", "p9"))
			},
			want: "duplicate_slot_records",
		},
		{
			name:  "4 missing_slot_records",
			tweak: func(s *layoutState) { s.SlotRecords = s.SlotRecords[:2] }, want: "missing_slot_records",
		},
		{
			name: "5 extra_slot_records",
			tweak: func(s *layoutState) {
				s.SlotRecords = append(s.SlotRecords, layoutTestSlot("s4", "p9"))
			},
			want: "extra_slot_records",
		},
		{
			name:  "6 selected_slot_missing",
			tweak: func(s *layoutState) { s.SelectedSlotID = layoutTestPtr("ghost") }, want: "selected_slot_missing",
		},
		{
			name:  "7 non_finite_ratio infinity",
			tweak: func(s *layoutState) { s.Root.Branch.Ratio = math.Inf(1) }, want: "non_finite_ratio",
		},
		{
			name:  "7 non_finite_ratio nan in a nested branch",
			tweak: func(s *layoutState) { s.Root.Branch.First.Branch.Ratio = math.NaN() }, want: "non_finite_ratio",
		},
		{
			name:  "8 out_of_range_ratio zero",
			tweak: func(s *layoutState) { s.Root.Branch.Ratio = 0 }, want: "out_of_range_ratio",
		},
		{
			name:  "8 out_of_range_ratio one",
			tweak: func(s *layoutState) { s.Root.Branch.Ratio = 1 }, want: "out_of_range_ratio",
		},
		{
			name:  "8 out_of_range_ratio negative",
			tweak: func(s *layoutState) { s.Root.Branch.Ratio = -0.1 }, want: "out_of_range_ratio",
		},
		{
			name:  "8 out_of_range_ratio above one in a nested branch",
			tweak: func(s *layoutState) { s.Root.Branch.First.Branch.Ratio = 1.1 }, want: "out_of_range_ratio",
		},
		{
			name:  "9 empty_slot_content",
			tweak: func(s *layoutState) { s.SlotRecords[2].ContentIDs = nil }, want: "empty_slot_content",
		},
		{
			name:  "10 duplicate_content_ids",
			tweak: func(s *layoutState) { s.SlotRecords[2].ContentIDs = []string{"p1"} }, want: "duplicate_content_ids",
		},
		{
			name: "11 missing_content_records", tweak: func(*layoutState) {},
			contentIDs: []string{"p1", "p2"}, want: "missing_content_records",
		},
		{
			name: "12 selected_content_missing",
			tweak: func(s *layoutState) {
				s.SlotRecords[0].SelectedContentID = layoutTestPtr("ghost")
			},
			want: "selected_content_missing",
		},
		{
			name: "order: version before duplicate slots",
			tweak: func(s *layoutState) {
				s.Version = 2
				s.SlotRecords = append(s.SlotRecords, layoutTestSlot("s1", "p9"))
			},
			want: "unsupported_version",
		},
		{
			name: "order: ratio before empty content, content set last",
			tweak: func(s *layoutState) {
				s.Root.Branch.Ratio = 1
				s.SlotRecords[2].ContentIDs = nil
				s.SlotRecords[0].SelectedContentID = layoutTestPtr("ghost")
			},
			contentIDs: []string{"nope"}, want: "out_of_range_ratio",
		},
		{
			name: "order: missing content records before selected content",
			tweak: func(s *layoutState) {
				s.SlotRecords[0].SelectedContentID = layoutTestPtr("ghost")
			},
			contentIDs: []string{"p1"}, want: "missing_content_records",
		},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			state := layoutTestState()
			c.tweak(&state)
			err := state.validate(c.contentIDs)
			if c.want == "" {
				if err != nil {
					t.Fatalf("validate: %v", err)
				}
				return
			}
			var invalid *layoutInvalid
			if !errors.As(err, &invalid) || invalid.Reason != c.want {
				t.Fatalf("validate = %v, want reason %s", err, c.want)
			}
		})
	}
}

type layoutOpCase struct {
	name     string
	from     func() layoutState // defaults to layoutTestState
	op       func(s *layoutState) error
	err      error    // expected sentinel; the state must stay unchanged
	want     string   // layoutTestDescribe of the result
	touched  []string // slots allowed to change updatedAt, appear or disappear
	branches []string // branches allowed to change ratio, appear or disappear
	check    func(t *testing.T, got *layoutState)
}

func runLayoutOpCases(t *testing.T, cases []layoutOpCase) {
	t.Helper()
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			state := layoutTestState()
			if c.from != nil {
				state = c.from()
			}
			before := state.clone()
			err := c.op(&state)
			if c.err != nil {
				if !errors.Is(err, c.err) {
					t.Fatalf("error = %v, want %v", err, c.err)
				}
				if !reflect.DeepEqual(state, before) {
					t.Fatalf("a failed operation changed the state: %s", layoutTestDescribe(&state))
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			if verr := state.validate(nil); verr != nil {
				t.Fatalf("result is invalid: %v", verr)
			}
			if got := layoutTestDescribe(&state); got != c.want {
				t.Fatalf("result\n got %s\nwant %s", got, c.want)
			}
			for _, slot := range before.SlotRecords {
				if slices.Contains(c.touched, slot.ID) {
					continue
				}
				now := state.slot(slot.ID)
				if now == nil || now.UpdatedAt != slot.UpdatedAt {
					t.Fatalf("untouched slot %s changed: %+v", slot.ID, now)
				}
			}
			after := layoutTestRatios(state.Root, nil)
			for id, ratio := range layoutTestRatios(before.Root, nil) {
				if got, ok := after[id]; !slices.Contains(c.branches, id) && (!ok || got != ratio) {
					t.Fatalf("untouched branch %s changed: %v (present %v), was %v", id, got, ok, ratio)
				}
			}
			if c.check != nil {
				c.check(t, &state)
			}
		})
	}
}

func layoutTestSplitArgs(target, newSlot, branch, pane, axis string, newFirst bool) layoutSplit {
	return layoutSplit{
		TargetSlotID: target, NewSlotID: newSlot, BranchID: branch, PaneID: pane, Axis: axis,
		NewFirst: newFirst,
	}
}

func TestLayoutOperations(t *testing.T) {
	const base = "(H b1 0.5 (V b2 0.3 s1 s2) s3)"

	t.Run("appendPane", func(t *testing.T) {
		runLayoutOpCases(t, []layoutOpCase{
			{
				name: "appends to the slot",
				op:   func(s *layoutState) error { return s.appendPane("s3", "p6", layoutTestNow) },
				want: base + " | s1=p1,p2,p3 s2=p4 s3=p5,p6", touched: []string{"s3"},
				check: func(t *testing.T, got *layoutState) {
					if got.slot("s3").UpdatedAt != layoutTestNowStamp {
						t.Fatalf("updatedAt = %s", got.slot("s3").UpdatedAt)
					}
				},
			},
			{
				name: "unknown slot", err: errLayoutSlotNotFound,
				op: func(s *layoutState) error { return s.appendPane("ghost", "p6", layoutTestNow) },
			},
			{
				name: "duplicate pane", err: errLayoutPaneExists,
				op: func(s *layoutState) error { return s.appendPane("s3", "p1", layoutTestNow) },
			},
		})
	})

	t.Run("removePane", func(t *testing.T) {
		runLayoutOpCases(t, []layoutOpCase{
			{
				name: "last pane of a slot removes it and collapses the parent",
				op:   func(s *layoutState) error { return s.removePane("p5", layoutTestNow) },
				want: "(V b2 0.3 s1 s2) | s1=p1,p2,p3 s2=p4", touched: []string{"s3"}, branches: []string{"b1"},
			},
			{
				name: "nested collapse keeps the sibling and clears the dangling slot selection",
				op:   func(s *layoutState) error { return s.removePane("p4", layoutTestNow) },
				want: "(H b1 0.5 s1 s3) | s1=p1,p2,p3 s3=p5", touched: []string{"s2"}, branches: []string{"b2"},
				check: func(t *testing.T, got *layoutState) {
					if got.SelectedSlotID != nil {
						t.Fatalf("selectedSlotID = %s", *got.SelectedSlotID)
					}
				},
			},
			{
				name: "removing a first child collapses to the second",
				from: func() layoutState {
					s := layoutTestState()
					s.SlotRecords[0].ContentIDs = []string{"p1"}
					return s
				},
				op:   func(s *layoutState) error { return s.removePane("p1", layoutTestNow) },
				want: "(H b1 0.5 s2 s3) | s2=p4 s3=p5", touched: []string{"s1"}, branches: []string{"b2"},
			},
			{
				name: "one of several panes clears a dangling content selection",
				op:   func(s *layoutState) error { return s.removePane("p2", layoutTestNow) },
				want: base + " | s1=p1,p3 s2=p4 s3=p5", touched: []string{"s1"},
				check: func(t *testing.T, got *layoutState) {
					slot := got.slot("s1")
					if slot.SelectedContentID != nil || slot.UpdatedAt != layoutTestNowStamp {
						t.Fatalf("slot = %+v", slot)
					}
				},
			},
			{
				name: "a selection naming another pane survives",
				op:   func(s *layoutState) error { return s.removePane("p1", layoutTestNow) },
				want: base + " | s1=p2,p3 s2=p4 s3=p5", touched: []string{"s1"},
				check: func(t *testing.T, got *layoutState) {
					if sel := got.slot("s1").SelectedContentID; sel == nil || *sel != "p2" {
						t.Fatalf("selectedContentID = %v", sel)
					}
				},
			},
			{
				name: "last pane of the last slot", err: errLayoutLastPane, from: layoutTestSingleLeaf,
				op: func(s *layoutState) error { return s.removePane("p1", layoutTestNow) },
			},
			{
				name: "unknown pane", err: errLayoutPaneNotFound,
				op: func(s *layoutState) error { return s.removePane("ghost", layoutTestNow) },
			},
		})
	})

	t.Run("movePane", func(t *testing.T) {
		runLayoutOpCases(t, []layoutOpCase{
			{
				name: "inserts at the index and clears the source selection",
				op:   func(s *layoutState) error { return s.movePane("p2", "s3", 0, layoutTestNow) },
				want: base + " | s1=p1,p3 s2=p4 s3=p2,p5", touched: []string{"s1", "s3"},
				check: func(t *testing.T, got *layoutState) {
					if got.slot("s1").SelectedContentID != nil {
						t.Fatal("source selection dangles")
					}
					if got.slot("s1").UpdatedAt != layoutTestNowStamp || got.slot("s3").UpdatedAt != layoutTestNowStamp {
						t.Fatal("changed slots were not stamped")
					}
				},
			},
			{
				name: "index above the length appends",
				op:   func(s *layoutState) error { return s.movePane("p1", "s3", 99, layoutTestNow) },
				want: base + " | s1=p2,p3 s2=p4 s3=p5,p1", touched: []string{"s1", "s3"},
			},
			{
				name: "layoutEnd appends",
				op:   func(s *layoutState) error { return s.movePane("p1", "s3", layoutEnd, layoutTestNow) },
				want: base + " | s1=p2,p3 s2=p4 s3=p5,p1", touched: []string{"s1", "s3"},
			},
			{
				name: "negative index inserts first",
				op:   func(s *layoutState) error { return s.movePane("p1", "s3", -4, layoutTestNow) },
				want: base + " | s1=p2,p3 s2=p4 s3=p1,p5", touched: []string{"s1", "s3"},
			},
			{
				name: "within the same slot it reorders",
				op:   func(s *layoutState) error { return s.movePane("p1", "s1", layoutEnd, layoutTestNow) },
				want: base + " | s1=p2,p3,p1 s2=p4 s3=p5", touched: []string{"s1"},
			},
			{
				name: "emptied source collapses",
				op:   func(s *layoutState) error { return s.movePane("p4", "s1", layoutEnd, layoutTestNow) },
				want: "(H b1 0.5 s1 s3) | s1=p1,p2,p3,p4 s3=p5", touched: []string{"s1", "s2"}, branches: []string{"b2"},
				check: func(t *testing.T, got *layoutState) {
					if got.SelectedSlotID != nil {
						t.Fatalf("selectedSlotID = %s", *got.SelectedSlotID)
					}
				},
			},
			{
				name: "unknown pane", err: errLayoutPaneNotFound,
				op: func(s *layoutState) error { return s.movePane("ghost", "s3", 0, layoutTestNow) },
			},
			{
				name: "unknown slot", err: errLayoutSlotNotFound,
				op: func(s *layoutState) error { return s.movePane("p1", "ghost", 0, layoutTestNow) },
			},
		})
	})

	t.Run("reorderPane", func(t *testing.T) {
		reorder := func(pane string, index int, wantChanged bool) func(s *layoutState) error {
			return func(s *layoutState) error {
				changed, err := s.reorderPane(pane, index, layoutTestNow)
				if err == nil && changed != wantChanged {
					return fmt.Errorf("changed = %v, want %v", changed, wantChanged)
				}
				return err
			}
		}
		const unchanged = base + " | s1=p1,p2,p3 s2=p4 s3=p5"
		runLayoutOpCases(t, []layoutOpCase{
			{name: "no-op at the source index", op: reorder("p2", 1, false), want: unchanged},
			{name: "no-op just after the source", op: reorder("p2", 2, false), want: unchanged},
			{name: "no-op first pane at zero", op: reorder("p1", 0, false), want: unchanged},
			{
				name: "moving down adjusts the index", op: reorder("p1", 3, true),
				want: base + " | s1=p2,p3,p1 s2=p4 s3=p5", touched: []string{"s1"},
				check: func(t *testing.T, got *layoutState) {
					if got.slot("s1").UpdatedAt != layoutTestNowStamp {
						t.Fatal("slot was not stamped")
					}
				},
			},
			{
				name: "moving down by one slot", op: reorder("p1", 2, true),
				want: base + " | s1=p2,p1,p3 s2=p4 s3=p5", touched: []string{"s1"},
			},
			{
				name: "moving up", op: reorder("p3", 0, true),
				want: base + " | s1=p3,p1,p2 s2=p4 s3=p5", touched: []string{"s1"},
			},
			{
				name: "moving up to the middle", op: reorder("p3", 1, true),
				want: base + " | s1=p1,p3,p2 s2=p4 s3=p5", touched: []string{"s1"},
			},
			{
				name: "index above the length clamps", op: reorder("p1", 99, true),
				want: base + " | s1=p2,p3,p1 s2=p4 s3=p5", touched: []string{"s1"},
			},
			{
				name: "negative index clamps", op: reorder("p3", -2, true),
				want: base + " | s1=p3,p1,p2 s2=p4 s3=p5", touched: []string{"s1"},
			},
			{
				name: "unknown pane", err: errLayoutPaneNotFound, op: reorder("ghost", 0, false),
			},
		})
	})

	t.Run("splitSlot", func(t *testing.T) {
		runLayoutOpCases(t, []layoutOpCase{
			{
				name: "horizontal with the new slot second",
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("s3", "s6", "b3", "p6", layoutAxisHorizontal, false), layoutTestNow)
				},
				want:    "(H b1 0.5 (V b2 0.3 s1 s2) (H b3 0.5 s3 s6)) | s1=p1,p2,p3 s2=p4 s3=p5 s6=p6",
				touched: []string{"s6"}, branches: []string{"b3"},
				check: func(t *testing.T, got *layoutState) {
					s6 := got.slot("s6")
					if s6.CreatedAt != layoutTestNowStamp || s6.UpdatedAt != layoutTestNowStamp {
						t.Fatalf("new slot dates = %s, %s", s6.CreatedAt, s6.UpdatedAt)
					}
				},
			},
			{
				name: "vertical with the new slot first",
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("s1", "s6", "b3", "p6", layoutAxisVertical, true), layoutTestNow)
				},
				want:    "(H b1 0.5 (V b2 0.3 (V b3 0.5 s6 s1) s2) s3) | s1=p1,p2,p3 s2=p4 s3=p5 s6=p6",
				touched: []string{"s6"}, branches: []string{"b3"},
			},
			{
				name: "single leaf becomes a split", from: layoutTestSingleLeaf,
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("s1", "s2", "b1", "p2", layoutAxisHorizontal, false), layoutTestNow)
				},
				want: "(H b1 0.5 s1 s2) | s1=p1 s2=p2", touched: []string{"s2"}, branches: []string{"b1"},
			},
			{
				name: "duplicate slot id", err: errLayoutSlotExists,
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("s3", "s2", "b3", "p6", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "duplicate branch id", err: errLayoutBranchExists,
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("s3", "s6", "b2", "p6", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "existing pane", err: errLayoutPaneExists,
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("s3", "s6", "b3", "p1", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "unknown target", err: errLayoutSlotNotFound,
				op: func(s *layoutState) error {
					return s.splitSlot(layoutTestSplitArgs("ghost", "s6", "b3", "p6", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
		})
	})

	t.Run("splitSlotWithPane", func(t *testing.T) {
		runLayoutOpCases(t, []layoutOpCase{
			{
				name: "emptied source collapses before the split",
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s3", "s6", "b3", "p4", layoutAxisHorizontal, false), layoutTestNow)
				},
				want:    "(H b1 0.5 s1 (H b3 0.5 s3 s6)) | s1=p1,p2,p3 s3=p5 s6=p4",
				touched: []string{"s2", "s6"}, branches: []string{"b2", "b3"},
			},
			{
				name: "partial source keeps its slot",
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s3", "s6", "b3", "p3", layoutAxisVertical, false), layoutTestNow)
				},
				want:    "(H b1 0.5 (V b2 0.3 s1 s2) (V b3 0.5 s3 s6)) | s1=p1,p2 s2=p4 s3=p5 s6=p3",
				touched: []string{"s1", "s6"}, branches: []string{"b3"},
				check: func(t *testing.T, got *layoutState) {
					if got.slot("s1").UpdatedAt != layoutTestNowStamp || got.slot("s6").CreatedAt != layoutTestNowStamp {
						t.Fatal("changed slots were not stamped")
					}
				},
			},
			{
				name: "a pane splits its own slot when others remain",
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s1", "s6", "b3", "p2", layoutAxisHorizontal, true), layoutTestNow)
				},
				want:    "(H b1 0.5 (V b2 0.3 (H b3 0.5 s6 s1) s2) s3) | s1=p1,p3 s2=p4 s3=p5 s6=p2",
				touched: []string{"s1", "s6"}, branches: []string{"b3"},
				check: func(t *testing.T, got *layoutState) {
					if got.slot("s1").SelectedContentID != nil {
						t.Fatal("source selection dangles")
					}
				},
			},
			{
				name: "only pane onto its own slot", err: errLayoutEmptiesSplitTarget,
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s2", "s6", "b3", "p4", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "unknown pane", err: errLayoutPaneNotFound,
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s3", "s6", "b3", "ghost", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "unknown target", err: errLayoutSlotNotFound,
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("ghost", "s6", "b3", "p1", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "duplicate slot id", err: errLayoutSlotExists,
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s3", "s1", "b3", "p1", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
			{
				name: "duplicate branch id", err: errLayoutBranchExists,
				op: func(s *layoutState) error {
					return s.splitSlotWithPane(layoutTestSplitArgs("s3", "s6", "b1", "p1", layoutAxisHorizontal, false), layoutTestNow)
				},
			},
		})
	})

	t.Run("setRatio", func(t *testing.T) {
		ratio := func(id string, value float64) func(s *layoutState) error {
			return func(s *layoutState) error { return s.setRatio(id, value) }
		}
		runLayoutOpCases(t, []layoutOpCase{
			{
				name: "sets the ratio", op: ratio("b2", 0.6),
				want: "(H b1 0.5 (V b2 0.6 s1 s2) s3) | s1=p1,p2,p3 s2=p4 s3=p5", branches: []string{"b2"},
			},
			{
				name: "0.05 is stored as is", op: ratio("b1", 0.05),
				want: "(H b1 0.05 (V b2 0.3 s1 s2) s3) | s1=p1,p2,p3 s2=p4 s3=p5", branches: []string{"b1"},
			},
			{
				name: "0.95 is stored as is", op: ratio("b2", 0.95),
				want: "(H b1 0.5 (V b2 0.95 s1 s2) s3) | s1=p1,p2,p3 s2=p4 s3=p5", branches: []string{"b2"},
			},
			{name: "NaN", err: errLayoutRatioNotFinite, op: ratio("b1", math.NaN())},
			{name: "infinity", err: errLayoutRatioNotFinite, op: ratio("b1", math.Inf(-1))},
			{name: "unknown branch", err: errLayoutBranchNotFound, op: ratio("ghost", 0.5)},
		})
	})
}

func TestLayoutReplacePane(t *testing.T) {
	const base = "(H b1 0.5 (V b2 0.3 s1 s2) s3)"
	runLayoutOpCases(t, []layoutOpCase{
		{
			name: "keeps the slot, the index and the selection on the pane",
			op:   func(s *layoutState) error { return s.replacePane("p2", "n1", layoutTestNow) },
			want: base + " | s1=p1,n1,p3 s2=p4 s3=p5", touched: []string{"s1"},
			check: func(t *testing.T, got *layoutState) {
				slot := got.slot("s1")
				if sel := slot.SelectedContentID; sel == nil || *sel != "n1" || slot.UpdatedAt != layoutTestNowStamp {
					t.Fatalf("slot = %+v", slot)
				}
			},
		},
		{
			name: "a selection naming another pane survives",
			op:   func(s *layoutState) error { return s.replacePane("p3", "n1", layoutTestNow) },
			want: base + " | s1=p1,p2,n1 s2=p4 s3=p5", touched: []string{"s1"},
			check: func(t *testing.T, got *layoutState) {
				if sel := got.slot("s1").SelectedContentID; sel == nil || *sel != "p2" {
					t.Fatalf("selectedContentID = %v", sel)
				}
			},
		},
		{
			name: "the only pane of the only slot", from: layoutTestSingleLeaf,
			op:   func(s *layoutState) error { return s.replacePane("p1", "n1", layoutTestNow) },
			want: "s1 | s1=n1", touched: []string{"s1"},
		},
		{
			name: "unknown pane", err: errLayoutPaneNotFound,
			op: func(s *layoutState) error { return s.replacePane("ghost", "n1", layoutTestNow) },
		},
		{
			name: "new id already in the layout", err: errLayoutPaneExists,
			op: func(s *layoutState) error { return s.replacePane("p2", "p5", layoutTestNow) },
		},
	})
}
