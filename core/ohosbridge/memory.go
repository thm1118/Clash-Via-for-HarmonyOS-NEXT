package main

import (
	"runtime/debug"
	"runtime/metrics"
	"sync"
	"time"
)

// Process-local, event-driven scavenging. Never change GC pacing or impose a
// heap cap on the forwarding path. Coalesce back-to-back pressure callbacks.
var trimState struct {
	sync.Mutex
	running bool
	last    time.Time
	count   uint64
}

type heapSnapshot struct {
	free, objects, live, trims uint64
}

// The most recent GC's live set and the current heap are different:
// objects can include garbage and new allocations since that collection.
func readHeap() heapSnapshot {
	samples := []metrics.Sample{
		{Name: "/memory/classes/heap/free:bytes"},
		{Name: "/memory/classes/heap/objects:bytes"},
		{Name: "/gc/heap/live:bytes"},
	}
	metrics.Read(samples)
	trimState.Lock()
	count := trimState.count
	trimState.Unlock()
	return heapSnapshot{samples[0].Value.Uint64(), samples[1].Value.Uint64(), samples[2].Value.Uint64(), count}
}

func requestTrim(releasePreview func() bool) {
	trimState.Lock()
	cooling := time.Since(trimState.last) < 45*time.Second
	if trimState.running || (cooling && releasePreview == nil) {
		trimState.Unlock()
		return
	}
	trimState.running = true
	trimState.Unlock()
	go func() {
		defer func() {
			trimState.Lock()
			trimState.running = false
			trimState.Unlock()
		}()
		released := releasePreview != nil && releasePreview()
		h := readHeap()
		if !shouldTrim(h, cooling, released) {
			return
		}
		trimState.Lock()
		trimState.last = time.Now()
		trimState.Unlock()
		debug.FreeOSMemory()
		trimState.Lock()
		trimState.count++
		trimState.Unlock()
	}()
}

func shouldTrim(h heapSnapshot, cooling, releasedPreview bool) bool {
	// A completed UI parse can pin matchers counted as live by the last GC.
	// Only a new, large preview/validation can bypass the ordinary cooldown.
	if releasedPreview && h.objects >= 16<<20 {
		return true
	}
	return !cooling && worthTrimming(h.free, h.objects, h.live)
}

func worthTrimming(free, objects, live uint64) bool {
	// Only free is definitely reclaimable. Growth since the last GC may
	// include transient YAML/parser allocations from startup and reloads.
	return free >= 4<<20 || (objects > live && objects-live >= 8<<20)
}
