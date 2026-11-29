package failover

import (
	"testing"
	"time"
)

func TestDecideCooldown(t *testing.T) {
	now := time.Unix(1000000, 0)
	st := gateState{LastUnix: now.Add(-30 * time.Second).Unix(), WindowStart: now.Add(-30 * time.Second).Unix(), WindowCount: 1}
	ok, reason := decideWithReason(st, now, 300*time.Second, 2)
	if ok {
		t.Fatalf("冷却期内应拒绝，reason=%s", reason)
	}
}

func TestDecideAfterCooldown(t *testing.T) {
	now := time.Unix(1000000, 0)
	st := gateState{LastUnix: now.Add(-600 * time.Second).Unix(), WindowStart: now.Add(-600 * time.Second).Unix(), WindowCount: 1}
	if ok, reason := decideWithReason(st, now, 300*time.Second, 2); !ok {
		t.Fatalf("冷却期已过应允许，reason=%s", reason)
	}
}

func TestDecideMaxPerHour(t *testing.T) {
	now := time.Unix(1000000, 0)
	st := gateState{LastUnix: now.Add(-600 * time.Second).Unix(), WindowStart: now.Add(-30 * time.Minute).Unix(), WindowCount: 2}
	if ok, reason := decideWithReason(st, now, 300*time.Second, 2); ok {
		t.Fatalf("达到每小时上限应拒绝，reason=%s", reason)
	}
}

func TestDecideWindowReset(t *testing.T) {
	now := time.Unix(1000000, 0)
	// 窗口已超过 1 小时，计数应清零
	st := gateState{WindowStart: now.Add(-2 * time.Hour).Unix(), WindowCount: 99, LastUnix: now.Add(-2 * time.Hour).Unix()}
	if ok, reason := decideWithReason(st, now, 300*time.Second, 2); !ok {
		t.Fatalf("窗口应已重置，reason=%s", reason)
	}
}

func TestDecideEmptyState(t *testing.T) {
	if ok, reason := decideWithReason(gateState{}, time.Now(), 300*time.Second, 2); !ok {
		t.Fatalf("空账本应允许，reason=%s", reason)
	}
}
