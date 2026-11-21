// Copyright (c) 2025-2026 NoodleCore / Michael van Erp
// SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

# JIT Metrics Collector
#
# Collects and aggregates metrics for JIT compiler operations.

import time from std

# Global metrics instance for convenience
let _global_metrics = null

class JITMetrics:
    """
    Metrics collection system for JIT compiler performance monitoring.

    Tracks compilation times, cache hits/misses, optimization events,
    and other performance indicators.
    """
    
    fn init():
        self._events = []
        self._counters = {}
        self._timers = {}
        self._start_times = {}

    fn record(event: dict) -> void:
        """
        Record a JIT event.

        Args:
            event: Dictionary containing event data with at minimum:
                   - 'type': Event type (e.g., 'compile', 'cache_hit', 'optimize')
                   - Optional: 'duration', 'function_name', 'details'
        """
        let event_copy = event.copy()
        event_copy['_timestamp'] = time.now()
        self._events.push(event_copy)

        let event_type = event.get('type', 'unknown')
        let counter_key = "total_" + event_type
        self._counters[counter_key] = self._counters.get(counter_key, 0) + 1

        if event.has('duration'):
            let timer_key = event_type + "_duration"
            if not self._timers.has(timer_key):
                self._timers[timer_key] = []
            self._timers[timer_key].push(event['duration'])

    fn start_timer(name: str) -> void:
        """Start a named timer for duration tracking."""
        self._start_times[name] = time.now()

    fn end_timer(name: str, event_type: str = null) -> float?:
        """
        End a named timer and optionally record the event.

        Args:
            name: Timer name (must match a start_timer call)
            event_type: If provided, records a timed event with this type

        Returns:
            Duration in seconds, or None if timer wasn't started
        """
        if not self._start_times.has(name):
            return null

        let duration = time.now() - self._start_times[name]
        self._start_times.delete(name)

        if event_type != null:
            self.record({
                'type': event_type,
                'name': name,
                'duration': duration
            })

        return duration

    fn increment(counter_name: str, amount: int = 1) -> void:
        """Increment a named counter."""
        self._counters[counter_name] = self._counters.get(counter_name, 0) + amount

    fn get_stats() -> dict:
        """
        Get aggregated statistics.

        Returns:
            Dictionary containing:
            - counters: All counter values
            - durations: Aggregated duration stats (min, max, avg, total)
            - event_counts: Number of events per type
            - total_events: Total event count
        """
        let stats = {
            'counters': self._counters.copy(),
            'durations': {},
            'event_counts': {},
            'total_events': len(self._events)
        }

        # Aggregate duration statistics
        for timer_name, durations in self._timers:
            if len(durations) > 0:
                let total = sum(durations)
                stats['durations'][timer_name] = {
                    'count': len(durations),
                    'total': total,
                    'min': min(durations),
                    'max': max(durations),
                    'avg': total / len(durations)
                }

        # Count events by type
        for event in self._events:
            let event_type = event.get('type', 'unknown')
            stats['event_counts'][event_type] = stats['event_counts'].get(event_type, 0) + 1

        return stats

    fn get_events(event_type: str = null, limit: int = 100) -> list:
        """
        Get recorded events, optionally filtered by type.

        Args:
            event_type: Filter by event type, or None for all
            limit: Maximum number of events to return

        Returns:
            List of events (most recent first)
        """
        let events = self._events
        if event_type != null:
            events = [e for e in events if e.get('type') == event_type]
        return events[-limit:][::-1]

    fn reset() -> void:
        """Clear all collected metrics."""
        self._events.clear()
        self._counters.clear()
        self._timers.clear()
        self._start_times.clear()


fn get_global_metrics() -> JITMetrics:
    """Get or create the global JIT metrics instance."""
    global _global_metrics
    if _global_metrics == null:
        _global_metrics = JITMetrics()
    return _global_metrics


fn reset_global_metrics() -> void:
    """Reset the global metrics instance."""
    global _global_metrics
    if _global_metrics != null:
        _global_metrics.reset()
