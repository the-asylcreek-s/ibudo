package remotegit

import "testing"

func TestConflictReplacementPreservesAttributes(t *testing.T) {
	t.Parallel()
	source := map[string][]byte{"user.attribute": []byte("original")}
	cases := []struct {
		name                string
		source, replacement map[string][]byte
		want                bool
	}{
		{"unchanged", source, source, true},
		{"system managed access", source, map[string][]byte{"user.attribute": []byte("original"), "com.apple.macl": {1}}, true},
		{"missing", source, nil, false},
		{"changed", source, map[string][]byte{"user.attribute": []byte("changed")}, false},
		{"unexpected", source, map[string][]byte{"user.attribute": []byte("original"), "user.extra": {1}}, false},
		{"added ACL", nil, map[string][]byte{"com.apple.system.Security": {1}}, false},
		{"changed existing access", map[string][]byte{"com.apple.macl": {1}}, map[string][]byte{"com.apple.macl": {2}}, false},
		{"missing empty attribute", map[string][]byte{"user.empty": {}}, nil, false},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if got := preservesConflictAttributes(tc.source, tc.replacement); got != tc.want {
				t.Fatalf("preserves attributes=%v, want %v", got, tc.want)
			}
		})
	}
}
