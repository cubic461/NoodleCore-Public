# Copyright (c) 2025-2026 NoodleCore / Michael van Erp
# SPDX-License-Identifier: PolyForm-Noncommercial-1.0.0

"""
Noodle Schedule Module - Job Scheduling System
Provides interval, time-based, and cron expression scheduling
"""

import time
import threading
import re
import hashlib
from datetime import datetime, timedelta
from typing import Callable, Dict, List, Optional, Any, Union
from dataclasses import dataclass, field
from enum import Enum
import logging

logger = logging.getLogger(__name__)


class JobType(Enum):
    """Type of scheduled job"""
    INTERVAL = "interval"
    AT_TIME = "at_time"
    CRON = "cron"
    ONE_TIME = "one_time"


@dataclass
class Job:
    """Represents a scheduled job"""
    id: str
    job_type: JobType
    callback: Callable
    args: tuple = field(default_factory=tuple)
    kwargs: dict = field(default_factory=dict)
    
    # Interval-based
    interval_seconds: Optional[float] = None
    interval_unit: Optional[str] = None  # seconds, minutes, hours, days
    
    # Time-based
    target_time: Optional[datetime] = None
    
    # Cron-based
    cron_expression: Optional[str] = None
    cron_parts: Optional[Dict[str, List[int]]] = None
    
    # State
    last_run: Optional[datetime] = None
    next_run: Optional[datetime] = None
    is_active: bool = True
    run_count: int = 0
    max_runs: Optional[int] = None
    
    # Tags for organization
    tags: List[str] = field(default_factory=list)
    name: Optional[str] = None


class ScheduleEngine:
    """
    Core scheduling engine for Noodle language.
    Supports intervals, one-time jobs, time-based, and cron expressions.
    """
    
    def __init__(self):
        self._jobs: Dict[str, Job] = {}
        self._lock = threading.RLock()
        self._running = False
        self._scheduler_thread: Optional[threading.Thread] = None
        self._check_interval = 1.0  # seconds
        self._job_counter = 0
        
    def _generate_job_id(self) -> str:
        """Generate unique job ID"""
        self._job_counter += 1
        timestamp = datetime.now().timestamp()
        raw = f"{timestamp}-{self._job_counter}"
        return hashlib.md5(raw.encode()).hexdigest()[:12]
    
    def every(self, interval: Union[int, float], unit: str = "seconds") -> 'ScheduleBuilder':
        """
        Schedule a job to run at regular intervals.
        
        Args:
            interval: Time interval
            unit: Unit of time (seconds, minutes, hours, days)
            
        Returns:
            ScheduleBuilder for chaining
            
        Example:
            schedule.every(5, "seconds").do(task)
            schedule.every(30, "minutes").do(cleanup)
            schedule.every(2, "hours").do(sync)
            schedule.every(1, "days").do(report)
        """
        return ScheduleBuilder(self, JobType.INTERVAL, interval=interval, unit=unit)
    
    def at(self, time_str: str) -> 'ScheduleBuilder':
        """
        Schedule a job to run at a specific time (one-time or recurring).
        
        Args:
            time_str: Time in "HH:MM" or "HH:MM:SS" format
            
        Returns:
            ScheduleBuilder for chaining
            
        Example:
            schedule.at("09:00").do(morning_task)  # Runs daily at 9 AM
            schedule.at("23:59").do(end_of_day)
        """
        return ScheduleBuilder(self, JobType.AT_TIME, time_str=time_str)
    
    def once(self, delay: Union[int, float, None] = None, at_time: Optional[str] = None) -> 'ScheduleBuilder':
        """
        Schedule a one-time job.
        
        Args:
            delay: Delay in seconds before running (optional)
            at_time: Specific time to run (optional)
            
        Returns:
            ScheduleBuilder for chaining
            
        Example:
            schedule.once(60).do(remind)  # Run once after 60 seconds
            schedule.once(at_time="15:30").do(reminder)  # Run once at 3:30 PM
        """
        if delay is not None:
            return ScheduleBuilder(self, JobType.ONE_TIME, delay=delay)
        elif at_time is not None:
            return ScheduleBuilder(self, JobType.ONE_TIME, at_time=at_time)
        else:
            return ScheduleBuilder(self, JobType.ONE_TIME, delay=0)
    
    def cron(self, expression: str) -> 'ScheduleBuilder':
        """
        Schedule a job using cron expression.
        
        Standard cron format: "minute hour day month weekday"
        
        Special characters:
            * : any value
            , : value list separator
            - : range of values
            / : step values
            
        Args:
            expression: Cron expression string
            
        Returns:
            ScheduleBuilder for chaining
            
        Example:
            schedule.cron("* * * * *").do(every_minute)      # Every minute
            schedule.cron("0 * * * *").do(hourly)            # Every hour
            schedule.cron("0 9 * * 1-5").do(weekday_9am)     # Weekdays at 9 AM
            schedule.cron("*/15 * * * *").do(every_15_min)   # Every 15 minutes
            schedule.cron("0 0 1 * *").do(monthly)           # First day of month
        """
        return ScheduleBuilder(self, JobType.CRON, cron_expr=expression)
    
    def cancel(self, job_id: str) -> bool:
        """
        Cancel a scheduled job.
        
        Args:
            job_id: ID of the job to cancel
            
        Returns:
            True if job was cancelled, False if not found
        """
        with self._lock:
            if job_id in self._jobs:
                self._jobs[job_id].is_active = False
                del self._jobs[job_id]
                logger.info(f"Cancelled job: {job_id}")
                return True
            logger.warning(f"Job not found: {job_id}")
            return False
    
    def pause(self, job_id: str) -> bool:
        """Pause a job without removing it"""
        with self._lock:
            if job_id in self._jobs:
                self._jobs[job_id].is_active = False
                return True
            return False
    
    def resume(self, job_id: str) -> bool:
        """Resume a paused job"""
        with self._lock:
            if job_id in self._jobs:
                self._jobs[job_id].is_active = True
                return True
            return False
    
    def get_job(self, job_id: str) -> Optional[Job]:
        """Get job by ID"""
        return self._jobs.get(job_id)
    
    def get_jobs(self, tag: Optional[str] = None, active_only: bool = True) -> List[Job]:
        """
        Get all jobs, optionally filtered by tag.
        
        Args:
            tag: Filter by tag (optional)
            active_only: Only return active jobs
            
        Returns:
            List of jobs
        """
        with self._lock:
            jobs = list(self._jobs.values())
            if active_only:
                jobs = [j for j in jobs if j.is_active]
            if tag:
                jobs = [j for j in jobs if tag in j.tags]
            return jobs
    
    def clear(self, tag: Optional[str] = None):
        """
        Clear all jobs or jobs with specific tag.
        
        Args:
            tag: Clear only jobs with this tag (optional)
        """
        with self._lock:
            if tag is None:
                self._jobs.clear()
            else:
                self._jobs = {
                    k: v for k, v in self._jobs.items() 
                    if tag not in v.tags
                }
    
    def _register_job(self, job: Job) -> str:
        """Register a job with the scheduler"""
        with self._lock:
            self._jobs[job.id] = job
            self._calculate_next_run(job)
            logger.info(f"Registered job: {job.id} ({job.job_type.value})")
            return job.id
    
    def _calculate_next_run(self, job: Job):
        """Calculate the next run time for a job"""
        now = datetime.now()
        
        if job.job_type == JobType.INTERVAL:
            if job.last_run:
                job.next_run = job.last_run + timedelta(seconds=job.interval_seconds)
            else:
                job.next_run = now + timedelta(seconds=job.interval_seconds)
                
        elif job.job_type == JobType.ONE_TIME:
            if job.interval_seconds is not None:
                job.next_run = now + timedelta(seconds=job.interval_seconds)
            elif job.target_time:
                job.next_run = job.target_time
                
        elif job.job_type == JobType.AT_TIME:
            # Parse time and set for today or tomorrow
            time_parts = job.cron_expression.split(":")  # Stored temporarily
            hour = int(time_parts[0])
            minute = int(time_parts[1])
            second = int(time_parts[2]) if len(time_parts) > 2 else 0
            
            target = now.replace(hour=hour, minute=minute, second=second, microsecond=0)
            if target <= now:
                target += timedelta(days=1)
            job.next_run = target
            
        elif job.job_type == JobType.CRON:
            job.next_run = self._next_cron_time(job.cron_parts, now)
    
    def _next_cron_time(self, cron_parts: Dict[str, List[int]], from_time: datetime) -> datetime:
        """Calculate next cron time from cron parts"""
        if not cron_parts:
            return from_time + timedelta(minutes=1)
        
        # Start from next minute
        next_time = from_time.replace(second=0, microsecond=0) + timedelta(minutes=1)
        
        # Search for next valid time (limit to prevent infinite loop)
        max_iterations = 366 * 24 * 60  # 1 year of minutes
        for _ in range(max_iterations):
            minute = next_time.minute
            hour = next_time.hour
            day = next_time.day
            month = next_time.month
            weekday = next_time.weekday()  # 0=Monday, 6=Sunday
            
            # Check all conditions
            if (minute in cron_parts.get('minute', [minute]) and
                hour in cron_parts.get('hour', [hour]) and
                day in cron_parts.get('day', [day]) and
                month in cron_parts.get('month', [month]) and
                weekday in cron_parts.get('weekday', [weekday])):
                return next_time
            
            next_time += timedelta(minutes=1)
        
        # Fallback: return far future
        return from_time + timedelta(days=365)
    
    def _execute_job(self, job: Job):
        """Execute a job callback"""
        try:
            logger.debug(f"Executing job: {job.id}")
            job.callback(*job.args, **job.kwargs)
            job.run_count += 1
            job.last_run = datetime.now()
            
            # Check if job has reached max runs
            if job.max_runs is not None and job.run_count >= job.max_runs:
                job.is_active = False
                logger.info(f"Job {job.id} completed max runs ({job.max_runs})")
            else:
                self._calculate_next_run(job)
                
        except Exception as e:
            logger.error(f"Error executing job {job.id}: {e}")
            job.is_active = False
    
    def _scheduler_loop(self):
        """Main scheduler loop"""
        while self._running:
            now = datetime.now()
            
            with self._lock:
                jobs_to_run = []
                for job in self._jobs.values():
                    if job.is_active and job.next_run and job.next_run <= now:
                        jobs_to_run.append(job)
            
            # Execute jobs outside lock
            for job in jobs_to_run:
                self._execute_job(job)
            
            time.sleep(self._check_interval)
    
    def start(self):
        """Start the scheduler"""
        if self._running:
            return
        
        self._running = True
        self._scheduler_thread = threading.Thread(
            target=self._scheduler_loop,
            daemon=True,
            name="NoodleScheduler"
        )
        self._scheduler_thread.start()
        logger.info("Scheduler started")
    
    def stop(self):
        """Stop the scheduler"""
        self._running = False
        if self._scheduler_thread:
            self._scheduler_thread.join(timeout=5)
        logger.info("Scheduler stopped")
    
    def run_pending(self):
        """
        Run all pending jobs (for manual scheduling without background thread).
        Call this periodically in your main loop.
        """
        now = datetime.now()
        
        with self._lock:
            jobs_to_run = []
            for job in self._jobs.values():
                if job.is_active and job.next_run and job.next_run <= now:
                    jobs_to_run.append(job)
        
        for job in jobs_to_run:
            self._execute_job(job)
    
    def run_all(self, delay_seconds: float = 0):
        """
        Run all active jobs immediately.
        
        Args:
            delay_seconds: Delay between jobs
        """
        with self._lock:
            jobs = [j for j in self._jobs.values() if j.is_active]
        
        for job in jobs:
            self._execute_job(job)
            if delay_seconds > 0:
                time.sleep(delay_seconds)


class ScheduleBuilder:
    """
    Builder pattern for creating scheduled jobs.
    Allows fluent chaining: schedule.every(5).seconds.do(task)
    """
    
    def __init__(self, engine: ScheduleEngine, job_type: JobType, 
                 interval: Optional[Union[int, float]] = None,
                 unit: Optional[str] = None,
                 time_str: Optional[str] = None,
                 cron_expr: Optional[str] = None,
                 delay: Optional[Union[int, float]] = None,
                 at_time: Optional[str] = None):
        self._engine = engine
        self._job_type = job_type
        self._interval = interval
        self._unit = unit
        self._time_str = time_str
        self._cron_expr = cron_expr
        self._delay = delay
        self._at_time = at_time
        
        self._callback: Optional[Callable] = None
        self._args: tuple = ()
        self._kwargs: dict = {}
        self._tags: List[str] = []
        self._name: Optional[str] = None
        self._max_runs: Optional[int] = None
        
    def do(self, callback: Callable, *args, **kwargs) -> str:
        """
        Set the callback and register the job.
        
        Args:
            callback: Function to call
            *args: Positional arguments for callback
            **kwargs: Keyword arguments for callback
            
        Returns:
            Job ID
        """
        self._callback = callback
        self._args = args
        self._kwargs = kwargs
        return self._build()
    
    def tag(self, *tags: str) -> 'ScheduleBuilder':
        """Add tags to the job"""
        self._tags.extend(tags)
        return self
    
    def name(self, name: str) -> 'ScheduleBuilder':
        """Set a name for the job"""
        self._name = name
        return self
    
    def max_runs(self, count: int) -> 'ScheduleBuilder':
        """Set maximum number of runs"""
        self._max_runs = count
        return self
    
    def _build(self) -> str:
        """Build and register the job"""
        job = Job(
            id=self._engine._generate_job_id(),
            job_type=self._job_type,
            callback=self._callback,
            args=self._args,
            kwargs=self._kwargs,
            tags=self._tags,
            name=self._name,
            max_runs=self._max_runs
        )
        
        # Set job-specific properties
        if self._job_type == JobType.INTERVAL:
            job.interval_unit = self._unit or "seconds"
            multiplier = {
                "seconds": 1,
                "minutes": 60,
                "hours": 3600,
                "days": 86400
            }
            job.interval_seconds = self._interval * multiplier.get(job.interval_unit, 1)
            
        elif self._job_type == JobType.AT_TIME:
            job.cron_expression = self._time_str  # Store temporarily
            
        elif self._job_type == JobType.ONE_TIME:
            if self._delay is not None:
                job.interval_seconds = self._delay
            elif self._at_time is not None:
                # Parse time string
                time_parts = self._at_time.split(":")
                hour = int(time_parts[0])
                minute = int(time_parts[1])
                second = int(time_parts[2]) if len(time_parts) > 2 else 0
                job.target_time = datetime.now().replace(
                    hour=hour, minute=minute, second=second, microsecond=0
                )
                
        elif self._job_type == JobType.CRON:
            job.cron_expression = self._cron_expr
            job.cron_parts = self._parse_cron_expression(self._cron_expr)
        
        return self._engine._register_job(job)
    
    def _parse_cron_expression(self, expression: str) -> Dict[str, List[int]]:
        """
        Parse cron expression into component lists.
        
        Format: minute hour day month weekday
        """
        parts = expression.strip().split()
        if len(parts) != 5:
            raise ValueError(f"Invalid cron expression: {expression}")
        
        ranges = {
            'minute': (0, 59),
            'hour': (0, 23),
            'day': (1, 31),
            'month': (1, 12),
            'weekday': (0, 6)
        }
        
        result = {}
        for i, (name, (min_val, max_val)) in enumerate(ranges.items()):
            result[name] = self._parse_cron_field(parts[i], min_val, max_val)
        
        return result
    
    def _parse_cron_field(self, field: str, min_val: int, max_val: int) -> List[int]:
        """Parse a single cron field"""
        values = set()
        
        # Handle comma-separated parts
        for part in field.split(','):
            part = part.strip()
            
            if part == '*':
                values.update(range(min_val, max_val + 1))
            elif '/' in part:
                # Step values: */5 or 1-10/2
                base, step = part.split('/')
                step = int(step)
                
                if base == '*':
                    values.update(range(min_val, max_val + 1, step))
                elif '-' in base:
                    start, end = map(int, base.split('-'))
                    values.update(range(start, end + 1, step))
                else:
                    start = int(base)
                    values.update(range(start, max_val + 1, step))
                    
            elif '-' in part:
                # Range: 1-5
                start, end = map(int, part.split('-'))
                values.update(range(start, end + 1))
            else:
                # Single value
                values.add(int(part))
        
        return sorted(values)


# Global scheduler instance
schedule = ScheduleEngine()


# Convenience functions for direct use
def every(interval: Union[int, float], unit: str = "seconds") -> ScheduleBuilder:
    """Schedule a recurring job"""
    return schedule.every(interval, unit)


def at(time_str: str) -> ScheduleBuilder:
    """Schedule a job at specific time"""
    return schedule.at(time_str)


def once(delay: Union[int, float, None] = None, at_time: Optional[str] = None) -> ScheduleBuilder:
    """Schedule a one-time job"""
    return schedule.once(delay, at_time)


def cron(expression: str) -> ScheduleBuilder:
    """Schedule using cron expression"""
    return schedule.cron(expression)


def cancel(job_id: str) -> bool:
    """Cancel a job"""
    return schedule.cancel(job_id)


def start():
    """Start the scheduler"""
    schedule.start()


def stop():
    """Stop the scheduler"""
    schedule.stop()


def run_pending():
    """Run pending jobs"""
    schedule.run_pending()


def get_jobs(tag: Optional[str] = None) -> List[Job]:
    """Get all jobs"""
    return schedule.get_jobs(tag)


def clear(tag: Optional[str] = None):
    """Clear jobs"""
    schedule.clear(tag)


# Example usage and tests
if __name__ == "__main__":
    # Example 1: Interval scheduling
    def hello():
        print(f"[{datetime.now()}] Hello from interval job!")
    
    job1 = schedule.every(5, "seconds").do(hello)
    print(f"Created interval job: {job1}")
    
    # Example 2: Cron expression
    def cron_job():
        print(f"[{datetime.now()}] Cron job executed!")
    
    job2 = schedule.cron("*/10 * * * *").tag("test", "cron").do(cron_job)
    print(f"Created cron job: {job2}")
    
    # Example 3: One-time job
    def one_time():
        print(f"[{datetime.now()}] One-time job executed!")
    
    job3 = schedule.once(15).do(one_time)
    print(f"Created one-time job: {job3}")
    
    # Example 4: Time-based
    def time_job():
        print(f"[{datetime.now()}] Time-based job!")
    
    # Run at next minute
    next_min = (datetime.now() + timedelta(minutes=1)).strftime("%H:%M")
    job4 = schedule.at(next_min).do(time_job)
    print(f"Created time job for {next_min}: {job4}")
    
    # Show all jobs
    print("\nAll jobs:")
    for job in schedule.get_jobs():
        print(f"  - {job.id}: {job.job_type.value}, next run: {job.next_run}")
    
    # Start scheduler
    print("\nStarting scheduler (press Ctrl+C to stop)...")
    schedule.start()
    
    try:
        while True:
            time.sleep(1)
    except KeyboardInterrupt:
        print("\nStopping scheduler...")
        schedule.stop()
        print("Done!")
