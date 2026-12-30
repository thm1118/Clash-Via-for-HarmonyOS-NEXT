package main

import "testing"

func TestReadHeap(t *testing.T) {
	if h := readHeap(); h.objects == 0 {
		t.Fatal("missing heap metrics")
	}
}

func TestTrimThresholds(t *testing.T) {
	for _, tc := range []struct {
		free, objects, live uint64
		want                bool
	}{
		{0, 4, 10, false}, {3, 12, 5, false}, {4, 8, 8, true},
		{0, 32, 24, true}, {1, 90, 89, false},
	} {
		if worthTrimming(tc.free<<20, tc.objects<<20, tc.live<<20) != tc.want {
			t.Fatalf("wrong trim decision %+v", tc)
		}
	}
}

func TestPreviewTrimIsolation(t *testing.T) {
	retained := heapSnapshot{objects: 20 << 20, live: 20 << 20}
	busy := heapSnapshot{objects: 32 << 20, live: 20 << 20}
	small := heapSnapshot{objects: 5 << 20, live: 5 << 20}
	for _, cooling := range []bool{false, true} {
		if shouldTrim(retained, cooling, false) || !shouldTrim(retained, cooling, true) {
			t.Fatalf("retained cache decision, cooling=%v", cooling)
		}
		if shouldTrim(small, cooling, true) || shouldTrim(busy, cooling, false) == cooling {
			t.Fatalf("unexpected small-heap or tunnel decision, cooling=%v", cooling)
		}
	}
}
