package mysqldb

import "testing"

func TestGTIDSubset(t *testing.T) {
	cases := []struct {
		name string
		a, b string
		want bool
	}{
		{"完全相同", "3f9c:1-100", "3f9c:1-100", true},
		{"子集", "3f9c:1-50", "3f9c:1-100", true},
		{"区间被覆盖", "3f9c:40-60", "3f9c:1-100", true},
		{"空集", "", "3f9c:1-100", true},
		{"对端更多区间", "3f9c:1-10", "3f9c:1-10:20-90", true},
		{"缺 uuid", "aaaa:1-10", "3f9c:1-100", false},
		{"区间缺口", "3f9c:1-10:32-38", "3f9c:1-30:40-100", false},
		{"多 uuid 部分缺", "aaaa:1-5,bbbb:1-5", "aaaa:1-5", false},
		{"多 uuid 全有", "aaaa:1-5,bbbb:2-7", "aaaa:1-9,bbbb:1-9", true},
		{"单值", "3f9c:7", "3f9c:1-100", true},
		{"单值缺失", "3f9c:107", "3f9c:1-100", false},
	}
	for _, c := range cases {
		got, msg := GTIDSubset(c.a, c.b)
		if got != c.want {
			t.Errorf("%s: GTIDSubset(%q,%q)=%v(%s), want %v", c.name, c.a, c.b, got, msg, c.want)
		}
	}
}

func TestMergeIntervals(t *testing.T) {
	got := mergeIntervals([]interval{{1, 5}, {6, 10}, {20, 30}, {27, 40}})
	want := []interval{{1, 10}, {20, 40}}
	if len(got) != len(want) {
		t.Fatalf("got %v want %v", got, want)
	}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("got %v want %v", got, want)
		}
	}
}
