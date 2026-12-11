package aspid_tasks

import "core:sync"
import core "../aspid_core"

DAG_LOCAL_CAP :: 32

Task_Kind :: enum u8 {
    Task_Set,
    Pinned_Task,
}

Task_Range_Proc  :: #type proc(range_start, range_end: u32, thread_num: u32, data: rawptr)
Pinned_Task_Proc :: #type proc(thread_num: u32, data: rawptr)

Hot_Task_Atomics :: struct #align(64) {
    running_count:  i32,
    deps_remaining: i32,
    is_done:        u32,
}
#assert(size_of(Hot_Task_Atomics) == 64)

Dependency :: struct {
    prerequisite: ^Completable,
    dependent:    ^Completable,
    next:         ^Dependency,
}

Completable :: struct {
    using job:       core.Job_Header, // offset 0
    kind:            Task_Kind,
    target_thread:   u32,
    set_size:        u32,
    min_range:       u32,
    split_target:    u32,
    range_proc:      Task_Range_Proc,
    pinned_proc:     Pinned_Task_Proc,
    user_data:       rawptr,
    dependents_head: ^Dependency,
    atomics:         Hot_Task_Atomics,
}
#assert(offset_of(Completable, job) == 0)

Task_Set :: struct {
    using base: Completable,
}
#assert(offset_of(Task_Set, base) == 0)

Pinned_Task :: struct {
    using base: Completable,
}
#assert(offset_of(Pinned_Task, base) == 0)

// Обёртка, если система задач владеет своим Core_Scheduler (или может принимать ^Core_Scheduler извне)
Task_Scheduler :: struct {
    core: ^core.Core_Scheduler,
}

@(private)
pack_range :: #force_inline proc "contextless" (start, end: u32) -> u64 {
    return u64(start) | (u64(end) << 32)
}

@(private)
unpack_range :: #force_inline proc "contextless" (meta: u64) -> (u32, u32) {
    return u32(meta & 0xFFFF_FFFF), u32(meta >> 32)
}

task_scheduler_bind :: proc "contextless" (ts_sched: ^Task_Scheduler, c: ^core.Core_Scheduler) {
    ts_sched.core = c
}

task_set_init :: proc "contextless" (
    ts: ^Task_Set,
    set_size: u32,
    range_proc: Task_Range_Proc,
    user_data: rawptr = nil,
    min_range: u32 = 1,
    priority: core.Task_Priority = .Med,
) {
    ts.mpsc_node = {}
    ts.exec_proc = task_exec
    ts.priority = priority
    ts.flags = {}
    ts.init_meta = pack_range(0, set_size)

    ts.kind = .Task_Set
    ts.target_thread = 0
    ts.set_size = set_size
    ts.min_range = max(u32(1), min_range)
    ts.split_target = ts.min_range
    ts.range_proc = range_proc
    ts.pinned_proc = nil
    ts.user_data = user_data
    ts.dependents_head = nil
    sync.atomic_store_explicit(&ts.atomics.running_count, 0, .Relaxed)
    sync.atomic_store_explicit(&ts.atomics.deps_remaining, 0, .Relaxed)
    sync.atomic_store_explicit(&ts.atomics.is_done, 0, .Relaxed)
}

pinned_task_init :: proc "contextless" (
    pt: ^Pinned_Task,
    target_thread: u32,
    pinned_proc: Pinned_Task_Proc,
    user_data: rawptr = nil,
    priority: core.Task_Priority = .Med,
) {
    pt.mpsc_node = {}
    pt.exec_proc = task_exec
    pt.priority = priority
    pt.flags = {.Pinned}
    pt.init_meta = 0

    pt.kind = .Pinned_Task
    pt.target_thread = target_thread
    pt.set_size = 1
    pt.min_range = 1
    pt.split_target = 1
    pt.range_proc = nil
    pt.pinned_proc = pinned_proc
    pt.user_data = user_data
    pt.dependents_head = nil
    sync.atomic_store_explicit(&pt.atomics.running_count, 0, .Relaxed)
    sync.atomic_store_explicit(&pt.atomics.deps_remaining, 0, .Relaxed)
    sync.atomic_store_explicit(&pt.atomics.is_done, 0, .Relaxed)
}

sched_set_dependency :: proc "contextless" (
    dep: ^Dependency,
    prerequisite: ^Completable,
    dependent: ^Completable,
) {
    dep.prerequisite = prerequisite
    dep.dependent = dependent
    dep.next = prerequisite.dependents_head
    prerequisite.dependents_head = dep
    sync.atomic_add_explicit(&dependent.atomics.deps_remaining, 1, .Relaxed)
}

task_is_complete :: proc "contextless" (task: ^Completable) -> bool {
    return sync.atomic_load_explicit(&task.atomics.is_done, .Acquire) == 1
}

sched_add_task_set :: proc(sched: ^Task_Scheduler, ts: ^Task_Set) {
    assert(sync.atomic_load_explicit(&ts.atomics.deps_remaining, .Acquire) == 0,
           "sched_add_task_set called on task with unsatisfied dependencies")
    schedule_completable(sched.core, &ts.base, core.core_current_thread_id(sched.core))
}

sched_add_pinned_task :: proc(sched: ^Task_Scheduler, pt: ^Pinned_Task) {
    assert(sync.atomic_load_explicit(&pt.atomics.deps_remaining, .Acquire) == 0,
           "sched_add_pinned_task called on task with unsatisfied dependencies")
    schedule_completable(sched.core, &pt.base, core.core_current_thread_id(sched.core))
}

sched_wait_for_task :: proc(sched: ^Task_Scheduler, task: ^Completable) {
    core.core_wait_u32_eq(sched.core, &task.atomics.is_done, 1)
}

@(private)
compute_split_target :: proc "contextless" (c: ^core.Core_Scheduler, task: ^Completable) -> u32 {
    target := max(u32(1), task.min_range)
    n := core.core_num_threads(c)
    if n > 1 && task.set_size > 0 {
        chunks := 8 * n
        adaptive := (task.set_size + chunks - 1) / chunks
        if adaptive > target {
            target = adaptive
        }
    }
    return target
}

@(private)
schedule_completable :: proc(c: ^core.Core_Scheduler, task: ^Completable, caller_tid: i32) {
    sync.atomic_store_explicit(&task.atomics.is_done, 0, .Relaxed)

    if task.kind == .Pinned_Task {
        sync.atomic_store_explicit(&task.atomics.running_count, 1, .Relaxed)
        core.core_push_to_thread(c, task.target_thread, &task.job, 0)
        return
    }

    task.split_target = compute_split_target(c, task)
    sync.atomic_store_explicit(&task.atomics.running_count, 1, .Relaxed)

    if task.set_size == 0 {
        finish_sub_task(c, task, caller_tid)
        return
    }

    meta := pack_range(0, task.set_size)
    wake_all := task.set_size > task.split_target && core.core_num_threads(c) > 1
    if !core.core_push_work(c, &task.job, meta, wake_all, caller_tid) {
        task_exec(c, &task.job, meta, caller_tid)
    }
}

@(private)
task_exec :: proc(c: ^core.Core_Scheduler, job: ^core.Job_Header, meta: u64, my_tid: i32) {
    task := (^Completable)(job)
    if task.kind == .Pinned_Task {
        if task.pinned_proc != nil {
            exec_tid := my_tid >= 0 ? u32(my_tid) : task.target_thread
            task.pinned_proc(exec_tid, task.user_data)
        }
        finish_sub_task(c, task, my_tid)
        return
    }

    cur_start, cur_end := unpack_range(meta)
    target := task.split_target
    prio := task.priority

    if my_tid >= 0 {
        for cur_end - cur_start > target {
            mid := cur_start + (cur_end - cur_start) / 2
            if mid == cur_start || mid == cur_end {
                break
            }
            sync.atomic_add_explicit(&task.atomics.running_count, 1, .Relaxed)
            right_meta := pack_range(mid, cur_end)
            if core.core_push_deque(c, my_tid, prio, &task.job, right_meta, false) {
                cur_end = mid
            } else {
                sync.atomic_sub_explicit(&task.atomics.running_count, 1, .Relaxed)
                break
            }
        }
    }

    if task.range_proc != nil && cur_end > cur_start {
        exec_tid := my_tid >= 0 ? u32(my_tid) : 0
        task.range_proc(cur_start, cur_end, exec_tid, task.user_data)
    }
    finish_sub_task(c, task, my_tid)
}

@(private)
finish_sub_task :: proc(c: ^core.Core_Scheduler, task: ^Completable, my_tid: i32) {
    prev := sync.atomic_sub_explicit(&task.atomics.running_count, 1, .Acq_Rel)
    if prev != 1 {
        return
    }

    local_deps: [DAG_LOCAL_CAP]^Completable
    dyn_deps: []^Completable
    count := 0

    dep := task.dependents_head
    for dep != nil {
        if count < DAG_LOCAL_CAP {
            local_deps[count] = dep.dependent
        }
        count += 1
        dep = dep.next
    }

    deps_slice: []^Completable
    if count <= DAG_LOCAL_CAP {
        deps_slice = local_deps[:count]
    } else {
        alloc := core.core_allocator(c)
        dyn_deps = make([]^Completable, count, alloc)
        idx := 0
        d := task.dependents_head
        for d != nil {
            dyn_deps[idx] = d.dependent
            idx += 1
            d = d.next
        }
        deps_slice = dyn_deps
    }
    defer if dyn_deps != nil {
        delete(dyn_deps, core.core_allocator(c))
    }

    sync.atomic_store_explicit(&task.atomics.is_done, 1, .Release)
    core.core_signal_completion(c)

    for dependent in deps_slice {
        dep_prev := sync.atomic_sub_explicit(&dependent.atomics.deps_remaining, 1, .Acq_Rel)
        if dep_prev == 1 {
            schedule_completable(c, dependent, my_tid)
        }
    }
}
