package aspid_core

import "core:mem"
import "core:sync"
import si "core:sys/info"
import "core:thread"

@(private, thread_local)
tls_core: ^Core_Scheduler
@(private, thread_local)
tls_thread_id: i32

// --- Инициализация и память ---

@(private)
deque_init :: proc(d: ^Chase_Lev_Deque, capacity: int, allocator: mem.Allocator) -> bool {
    if capacity <= 0 || (capacity & (capacity - 1)) != 0 {
        return false
    }
    buf, err := make([]Work_Slot, capacity, allocator)
    if err != .None {
        return false
    }
    sync.atomic_store_explicit(&d.top.val, 0, .Relaxed)
    sync.atomic_store_explicit(&d.bottom.val, 0, .Relaxed)
    for &slot in buf {
        sync.atomic_store_explicit(&slot.w0, 0, .Relaxed)
        sync.atomic_store_explicit(&slot.w1, 0, .Relaxed)
    }
    d.cap = i64(capacity)
    d.mask = i64(capacity - 1)
    d.buffer = buf
    d.allocator = allocator
    return true
}

@(private)
deque_destroy :: proc(d: ^Chase_Lev_Deque) {
    delete(d.buffer, d.allocator)
    d.buffer = nil
}

@(private)
ec_init :: proc "contextless" (ec: ^Event_Count) {
    sync.atomic_store_explicit(&ec.epoch.val, 0, .Relaxed)
    sync.atomic_store_explicit(&ec.waiters.val, 0, .Relaxed)
}

@(private)
mpsc_init :: proc "contextless" (q: ^MPSC_Queue) {
    sync.atomic_store_explicit(&q.stub.next, nil, .Relaxed)
    sync.atomic_store_explicit(&q.enqueue_tail.ptr, &q.stub, .Relaxed)
    q.dequeue_head.ptr = &q.stub
}

core_init :: proc(
    core: ^Core_Scheduler,
    num_threads := 0,
    deque_capacity := 4096,
    allocator := context.allocator,
) -> bool {
    count := num_threads
    if count <= 0 {
        if _, logical, cores_ok := si.cpu_core_count(); cores_ok {
            count = max(1, logical)
        } else {
            count = 1
        }
    }

    slots, s_err := make([]Thread_Slot, count, allocator)
    if s_err != .None {
        return false
    }

    worker_count := count - 1
    workers: []^thread.Thread
    args: []Worker_Start_Arg
    if worker_count > 0 {
        w_err, a_err: mem.Allocator_Error
        workers, w_err = make([]^thread.Thread, worker_count, allocator)
        args, a_err = make([]Worker_Start_Arg, worker_count, allocator)
        if w_err != .None || a_err != .None {
            delete(workers, allocator)
            delete(args, allocator)
            delete(slots, allocator)
            return false
        }
    }

    for i in 0 ..< count {
        mpsc_init(&slots[i].pinned_queue)
        for p in 0 ..< NUM_PRIORITIES {
            if !deque_init(&slots[i].deques[p], deque_capacity, allocator) {
                for j in 0 ..= i {
                    for q in 0 ..< NUM_PRIORITIES {
                        if j < i || q < p {
                            deque_destroy(&slots[j].deques[q])
                        }
                    }
                }
                delete(workers, allocator)
                delete(args, allocator)
                delete(slots, allocator)
                return false
            }
        }
    }

    core.threads = slots
    core.workers = workers
    core.worker_args = args
    core.num_threads = u32(count)
    core.allocator = allocator
    ec_init(&core.idle_ec)
    ec_init(&core.completion_ec)
    sync.atomic_store_explicit(&core.shutting_down, 0, .Relaxed)
    sync.atomic_store_explicit(&core.ext_rr, 0, .Relaxed)

    tls_core = core
    tls_thread_id = 0

    for i in 0 ..< worker_count {
        core.worker_args[i] = Worker_Start_Arg{
            core      = core,
            thread_id = u32(i + 1),
        }
        core.workers[i] = thread.create_and_start_with_poly_data(&core.worker_args[i], worker_entry)
    }
    return true
}

core_destroy :: proc(core: ^Core_Scheduler) {
    if core.threads == nil {
        return
    }
    sync.atomic_store_explicit(&core.shutting_down, 1, .Release)
    ec_notify_all(&core.idle_ec)
    ec_notify_all(&core.completion_ec)

    for w in core.workers {
        thread.join(w)
        thread.destroy(w)
    }

    for &slot in core.threads {
        for p in 0 ..< NUM_PRIORITIES {
            deque_destroy(&slot.deques[p])
        }
    }
    delete(core.workers, core.allocator)
    delete(core.worker_args, core.allocator)
    delete(core.threads, core.allocator)

    core.workers = nil
    core.worker_args = nil
    core.threads = nil

    if tls_core == core {
        tls_core = nil
        tls_thread_id = 0
    }
}

core_num_threads :: proc "contextless" (core: ^Core_Scheduler) -> u32 {
    return core.num_threads
}

core_current_thread_id :: proc "contextless" (core: ^Core_Scheduler) -> i32 {
    if tls_core == core {
        return tls_thread_id
    }
    return -1
}

core_allocator :: proc "contextless" (core: ^Core_Scheduler) -> mem.Allocator {
    return core.allocator
}

// --- Уведомления (один Seq_Cst барьер на idle_ec и completion_ec) ---

@(private)
core_notify_workers_one :: proc "contextless" (core: ^Core_Scheduler) {
    sync.atomic_thread_fence(.Seq_Cst)
    if sync.atomic_load_explicit(&core.idle_ec.waiters.val, .Seq_Cst) > 0 {
        sync.atomic_add_explicit(&core.idle_ec.epoch.val, 1, .Release)
        sync.futex_signal(&core.idle_ec.epoch.val)
    }
    if sync.atomic_load_explicit(&core.completion_ec.waiters.val, .Seq_Cst) > 0 {
        sync.atomic_add_explicit(&core.completion_ec.epoch.val, 1, .Release)
        sync.futex_signal(&core.completion_ec.epoch.val)
    }
}

@(private)
core_notify_workers_all :: proc "contextless" (core: ^Core_Scheduler) {
    sync.atomic_thread_fence(.Seq_Cst)
    if sync.atomic_load_explicit(&core.idle_ec.waiters.val, .Seq_Cst) > 0 {
        sync.atomic_add_explicit(&core.idle_ec.epoch.val, 1, .Release)
        sync.futex_broadcast(&core.idle_ec.epoch.val)
    }
    if sync.atomic_load_explicit(&core.completion_ec.waiters.val, .Seq_Cst) > 0 {
        sync.atomic_add_explicit(&core.completion_ec.epoch.val, 1, .Release)
        sync.futex_broadcast(&core.completion_ec.epoch.val)
    }
}

core_signal_completion :: proc "contextless" (core: ^Core_Scheduler) {
    ec_notify_all(&core.completion_ec)
}

// --- Постановка работы ---

// Кладёт работу в локальный дек потока `tid` (вызывать только из самого потока `tid`).
// После успешного вызова к `job` обращаться нельзя! Если дек переполнен, возвращает false.
core_push_deque :: proc "contextless" (
    core: ^Core_Scheduler,
    tid: i32,
    prio: Task_Priority,
    job: ^Job_Header,
    meta: u64,
    wake_all: bool,
) -> bool {
    if deque_push(&core.threads[tid].deques[prio], Work_Item{job = job, meta = meta}) {
        if wake_all {
            core_notify_workers_all(core)
        } else {
            core_notify_workers_one(core)
        }
        return true
    }
    return false
}

// Универсальная отправка: из воркера — в локальный дек (или false при переполнении),
// из внешнего потока — через MPSC на один из воркеров.
core_push_work :: proc "contextless" (
    core: ^Core_Scheduler,
    job: ^Job_Header,
    meta: u64,
    wake_all: bool,
    caller_tid: i32,
) -> bool {
    if caller_tid >= 0 {
        return core_push_deque(core, caller_tid, job.priority, job, meta, wake_all)
    }

    target: u32 = 0
    if core.num_threads > 1 {
        rr := sync.atomic_add_explicit(&core.ext_rr, 1, .Relaxed)
        target = 1 + (rr % (core.num_threads - 1))
    }
    job.init_meta = meta
    if wake_all {
        job.flags += {.Wake_All}
    }
    mpsc_push(&core.threads[target].pinned_queue, &job.mpsc_node)
    if target == 0 {
        ec_notify_all(&core.completion_ec)
    } else {
        core_notify_workers_all(core)
    }
    return true
}

// Отправка на конкретный поток (используется и для Pinned, и для Home-Core Affinity узлов сети).
core_push_to_thread :: proc "contextless" (
    core: ^Core_Scheduler,
    target_thread: u32,
    job: ^Job_Header,
    meta: u64,
) {
    target := target_thread % core.num_threads
    job.init_meta = meta
    mpsc_push(&core.threads[target].pinned_queue, &job.mpsc_node)
    if target == 0 {
        ec_notify_all(&core.completion_ec)
    } else {
        core_notify_workers_all(core)
    }
}

core_run_pinned :: proc(core: ^Core_Scheduler) {
    my_tid := core_current_thread_id(core)
    if my_tid < 0 {
        return
    }
    slot := &core.threads[my_tid]
    for {
        raw, ok := mpsc_pop_wait_contended(&slot.pinned_queue)
        if !ok {
            return
        }
        job := (^Job_Header)(raw)
        job.exec_proc(core, job, job.init_meta, my_tid)
    }
}

// --- Ожидание и рабочий цикл ---

core_wait_u32_eq :: proc(core: ^Core_Scheduler, flag: ^u32, expected: u32) {
    if sync.atomic_load_explicit(flag, .Acquire) == expected {
        return
    }

    my_tid := core_current_thread_id(core)
    for {
        if sync.atomic_load_explicit(flag, .Acquire) == expected {
            return
        }

        item, status := try_get_work(core, my_tid)
        switch status {
            case .Ok:
                item.job.exec_proc(core, item.job, item.meta, my_tid)
                continue
            case .Retry:
                sync.cpu_relax()
                continue
            case .Empty:
        }

        woke_early := false
        for _ in 0 ..< EC_SPIN_BUDGET {
            sync.cpu_relax()
            if sync.atomic_load_explicit(flag, .Acquire) == expected {
                return
            }
            item2, st2 := try_get_work(core, my_tid)
            if st2 == .Ok {
                item2.job.exec_proc(core, item2.job, item2.meta, my_tid)
                woke_early = true
                break
            }
            if st2 == .Retry {
                woke_early = true
                break
            }
        }
        if woke_early {
            continue
        }

        epoch := ec_prepare_wait(&core.completion_ec)
        if sync.atomic_load_explicit(flag, .Acquire) == expected {
            ec_cancel_wait(&core.completion_ec)
            return
        }
        item3, st3 := try_get_work(core, my_tid)
        if st3 == .Ok {
            ec_cancel_wait(&core.completion_ec)
            item3.job.exec_proc(core, item3.job, item3.meta, my_tid)
            continue
        }
        if st3 == .Retry {
            ec_cancel_wait(&core.completion_ec)
            continue
        }
        if sync.atomic_load_explicit(&core.shutting_down, .Acquire) == 1 {
            ec_cancel_wait(&core.completion_ec)
            return
        }

        ec_commit_wait(&core.completion_ec, epoch)
    }
}

@(private)
try_get_work :: proc(core: ^Core_Scheduler, my_tid: i32) -> (Work_Item, Try_Get_Status) {
    saw_retry := false

    if my_tid >= 0 {
        slot := &core.threads[my_tid]

        // 1. MPSC-очередь потока (Pinned и Affinity / внешние работы)
        pushed_stealable := 0
        need_wake_all := false
        returning_pinned := false
        pinned_item: Work_Item

        for {
            raw, p_status := mpsc_pop(&slot.pinned_queue)
            if p_status == .Ok {
                job := (^Job_Header)(raw)
                if .Pinned in job.flags {
                    pinned_item = Work_Item{job = job, meta = job.init_meta}
                    returning_pinned = true
                    break
                }

                prio := job.priority
                meta := job.init_meta
                if .Wake_All in job.flags {
                    need_wake_all = true
                }

                item := Work_Item{job = job, meta = meta}
                if deque_push(&slot.deques[prio], item) {
                    pushed_stealable += 1
                    continue
                }

                if pushed_stealable > 0 {
                    if need_wake_all || pushed_stealable > 1 {
                        core_notify_workers_all(core)
                    } else {
                        core_notify_workers_one(core)
                    }
                }
                return item, .Ok
            } else if p_status == .Contended {
                saw_retry = true
                break
            } else {
                break
            }
        }

        if returning_pinned {
            if pushed_stealable > 0 {
                if need_wake_all || pushed_stealable > 1 {
                    core_notify_workers_all(core)
                } else {
                    core_notify_workers_one(core)
                }
            }
            return pinned_item, .Ok
        }

        if pushed_stealable > 0 {
            if need_wake_all || pushed_stealable > 1 {
                core_notify_workers_all(core)
            }
        }

        // 2. Собственные деки Chase-Lev (High -> Med -> Low)
        for p in 0 ..< NUM_PRIORITIES {
            if item, ok := deque_pop(&slot.deques[p]); ok {
                return item, .Ok
            }
        }
    }

    // 3. Кража у других потоков (High -> Med -> Low)
    n := int(core.num_threads)
    start_idx := my_tid >= 0 ? int(my_tid) : 0
    for p in 0 ..< NUM_PRIORITIES {
        for offset in 0 ..< n {
            victim := (start_idx + offset) % n
            if my_tid >= 0 && victim == int(my_tid) {
                continue
            }
            item, st := deque_steal(&core.threads[victim].deques[p])
            switch st {
                case .Ok:    return item, .Ok
                case .Abort: saw_retry = true
                case .Empty:
            }
        }
    }

    if saw_retry {
        return {}, .Retry
    }
    return {}, .Empty
}

@(private)
worker_entry :: proc(arg: ^Worker_Start_Arg) {
    core := arg.core
    my_tid := i32(arg.thread_id)
    tls_core = core
    tls_thread_id = my_tid

    for {
        item, status := try_get_work(core, my_tid)
        switch status {
            case .Ok:
                item.job.exec_proc(core, item.job, item.meta, my_tid)
                 free_all(context.temp_allocator)
                continue
            case .Retry:
                sync.cpu_relax()
                continue
            case .Empty:
        }

        if sync.atomic_load_explicit(&core.shutting_down, .Acquire) == 1 {
            return
        }

        woke_early := false
        for _ in 0 ..< EC_SPIN_BUDGET {
            sync.cpu_relax()
            if sync.atomic_load_explicit(&core.shutting_down, .Acquire) == 1 {
                return
            }
            item2, st2 := try_get_work(core, my_tid)
            if st2 == .Ok {
                item2.job.exec_proc(core, item2.job, item2.meta, my_tid)
                woke_early = true
                break
            }
            if st2 == .Retry {
                woke_early = true
                break
            }
        }
        if woke_early {
            continue
        }

        epoch := ec_prepare_wait(&core.idle_ec)
        if sync.atomic_load_explicit(&core.shutting_down, .Acquire) == 1 {
            ec_cancel_wait(&core.idle_ec)
            return
        }
        item3, st3 := try_get_work(core, my_tid)
        if st3 == .Ok {
            ec_cancel_wait(&core.idle_ec)
            item3.job.exec_proc(core, item3.job, item3.meta, my_tid)
            continue
        }
        if st3 == .Retry {
            ec_cancel_wait(&core.idle_ec)
            continue
        }

        ec_commit_wait(&core.idle_ec, epoch)
    }
}
