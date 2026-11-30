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

func TestGTIDUUIDs(t *testing.T) {
	got := GTIDUUIDs("aaaa:1-10:20-30,bbbb:5")
	if got["aaaa"] != 21 {
		t.Fatalf("aaaa 事务数应为 21，实际 %d", got["aaaa"])
	}
	if got["bbbb"] != 1 {
		t.Fatalf("bbbb 事务数应为 1，实际 %d", got["bbbb"])
	}
	if len(got) != 2 {
		t.Fatalf("应只有 2 个 uuid，实际 %v", got)
	}
}

func TestGTIDGapCount(t *testing.T) {
	cases := []struct {
		name string
		a, b string
		want int64
	}{
		{"完全相同", "aaaa:1-10", "aaaa:1-10", 0},
		{"超前一截", "aaaa:1-100", "aaaa:1-50", 50},
		{"中间缺口", "aaaa:1-10:20-30", "aaaa:1-30", 0},
		{"多 uuid 部分缺失", "aaaa:1-10,bbbb:1-5", "aaaa:1-10", 5},
		{"空集", "", "aaaa:1-10", 0},
	}
	for _, c := range cases {
		if got := GTIDGapCount(c.a, c.b); got != c.want {
			t.Errorf("%s: GTIDGapCount(%q,%q)=%d, want %d", c.name, c.a, c.b, got, c.want)
		}
	}
}
