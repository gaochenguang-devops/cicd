package model

import "testing"

func TestWithReasonsDoesNotMutate(t *testing.T) {
	orig := &Snapshot{Node: "a", Reasons: []string{"base"}}
	got := orig.WithReasons("extra")
	if len(orig.Reasons) != 1 || orig.Reasons[0] != "base" {
		t.Fatalf("共享快照被修改: %v", orig.Reasons)
	}
	if len(got.Reasons) != 2 || got.Reasons[1] != "extra" {
		t.Fatalf("副本原因不正确: %v", got.Reasons)
	}
	// 再追加一次，确认互不影响
	got2 := orig.WithReasons("another")
	if got2.Reasons[1] != "another" {
		t.Fatalf("副本之间串味: %v", got2.Reasons)
	}
	if len(orig.Reasons) != 1 {
		t.Fatalf("原快照长度变化: %v", orig.Reasons)
	}
}

func TestWithReasonsNil(t *testing.T) {
	var s *Snapshot
	got := s.WithReasons("x")
	if got == nil || len(got.Reasons) != 1 || got.Reasons[0] != "x" {
		t.Fatalf("nil 快照处理错误: %+v", got)
	}
}
