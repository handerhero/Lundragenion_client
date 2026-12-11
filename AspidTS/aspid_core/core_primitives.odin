package aspid_core

import "core:sync"

// --- Chase-Lev Deque (Lê et al. 2013 + дешёвый pre-check в steal) ---

deque_push :: proc "contextless" (d: ^Chase_Lev_Deque, item: Work_Item) -> bool {
    b := sync.atomic_load_explicit(&d.bottom.val, .Relaxed)
    t := sync.atomic_load_explicit(&d.top.val, .Acquire)
    if b - t >= d.cap {
        return false
    }

    slot := &d.buffer[b & d.mask]
    w0, w1 := pack_work_item(item)
    sync.atomic_store_explicit(&slot.w0, w0, .Relaxed)
    sync.atomic_store_explicit(&slot.w1, w1, .Relaxed)

    sync.atomic_store_explicit(&d.bottom.val, b + 1, .Release)
    return true
}

deque_pop :: proc "contextless" (d: ^Chase_Lev_Deque) -> (Work_Item, bool) {
    b := sync.atomic_load_explicit(&d.bottom.val, .Relaxed) - 1
    sync.atomic_store_explicit(&d.bottom.val, b, .Relaxed)
    sync.atomic_thread_fence(.Seq_Cst)
    t := sync.atomic_load_explicit(&d.top.val, .Relaxed)

    if t <= b {
        slot := &d.buffer[b & d.mask]
        w0 := sync.atomic_load_explicit(&slot.w0, .Relaxed)
        w1 := sync.atomic_load_explicit(&slot.w1, .Relaxed)

        if t == b {
            _, ok := sync.atomic_compare_exchange_strong_explicit(&d.top.val, t, t + 1, .Seq_Cst, .Relaxed)
            sync.atomic_store_explicit(&d.bottom.val, b + 1, .Relaxed)
            if !ok {
                return {}, false
            }
        }
        return unpack_work_item(w0, w1), true
    }

    sync.atomic_store_explicit(&d.bottom.val, b + 1, .Relaxed)
    return {}, false
}

deque_steal :: proc "contextless" (d: ^Chase_Lev_Deque) -> (Work_Item, Steal_Status) {
    // Дешёвая проверка перед MFENCE: на пустых очередях убирает лишнюю нагрузку на шину
    t0 := sync.atomic_load_explicit(&d.top.val, .Acquire)
    b0 := sync.atomic_load_explicit(&d.bottom.val, .Acquire)
    if t0 >= b0 {
        return {}, .Empty
    }

    t := sync.atomic_load_explicit(&d.top.val, .Acquire)
    sync.atomic_thread_fence(.Seq_Cst)
    b := sync.atomic_load_explicit(&d.bottom.val, .Acquire)

    if t < b {
        slot := &d.buffer[t & d.mask]
        w0 := sync.atomic_load_explicit(&slot.w0, .Relaxed)
        w1 := sync.atomic_load_explicit(&slot.w1, .Relaxed)

        _, ok := sync.atomic_compare_exchange_strong_explicit(&d.top.val, t, t + 1, .Seq_Cst, .Relaxed)
        if !ok {
            return {}, .Abort
        }
        return unpack_work_item(w0, w1), .Ok
    }
    return {}, .Empty
}

// --- Vyukov Intrusive MPSC Queue ---

mpsc_push :: proc "contextless" (q: ^MPSC_Queue, node: ^MPSC_Node) {
    sync.atomic_store_explicit(&node.next, nil, .Relaxed)
    prev := sync.atomic_exchange_explicit(&q.enqueue_tail.ptr, node, .Acq_Rel)
    sync.atomic_store_explicit(&prev.next, node, .Release)
}

mpsc_pop :: proc "contextless" (q: ^MPSC_Queue) -> (^MPSC_Node, MPSC_Status) {
    tail := q.dequeue_head.ptr
    next := sync.atomic_load_explicit(&tail.next, .Acquire)

    if tail == &q.stub {
        if next == nil {
            if sync.atomic_load_explicit(&q.enqueue_tail.ptr, .Acquire) == &q.stub {
                return nil, .Empty
            }
            return nil, .Contended
        }
        q.dequeue_head.ptr = next
        tail = next
        next = sync.atomic_load_explicit(&next.next, .Acquire)
    }

    if next != nil {
        q.dequeue_head.ptr = next
        return tail, .Ok
    }

    enq := sync.atomic_load_explicit(&q.enqueue_tail.ptr, .Acquire)
    if tail != enq {
        return nil, .Contended
    }

    mpsc_push(q, &q.stub)
    next = sync.atomic_load_explicit(&tail.next, .Acquire)
    if next != nil {
        q.dequeue_head.ptr = next
        return tail, .Ok
    }
    return nil, .Contended
}

mpsc_pop_wait_contended :: proc "contextless" (q: ^MPSC_Queue) -> (^MPSC_Node, bool) {
    for {
        node, status := mpsc_pop(q)
        switch status {
            case .Ok:        return node, true
            case .Empty:     return nil, false
            case .Contended: sync.cpu_relax()
        }
    }
}

// --- Event_Count (Futex + Dekker) ---

ec_notify_one :: proc "contextless" (ec: ^Event_Count) {
    sync.atomic_thread_fence(.Seq_Cst)
    if sync.atomic_load_explicit(&ec.waiters.val, .Seq_Cst) > 0 {
        sync.atomic_add_explicit(&ec.epoch.val, 1, .Release)
        sync.futex_signal(&ec.epoch.val)
    }
}

ec_notify_all :: proc "contextless" (ec: ^Event_Count) {
    sync.atomic_thread_fence(.Seq_Cst)
    if sync.atomic_load_explicit(&ec.waiters.val, .Seq_Cst) > 0 {
        sync.atomic_add_explicit(&ec.epoch.val, 1, .Release)
        sync.futex_broadcast(&ec.epoch.val)
    }
}

ec_prepare_wait :: proc "contextless" (ec: ^Event_Count) -> u32 {
    sync.atomic_add_explicit(&ec.waiters.val, 1, .Seq_Cst)
    epoch := u32(sync.atomic_load_explicit(&ec.epoch.val, .Acquire))
    sync.atomic_thread_fence(.Seq_Cst)
    return epoch
}

ec_cancel_wait :: proc "contextless" (ec: ^Event_Count) {
    sync.atomic_sub_explicit(&ec.waiters.val, 1, .Relaxed)
}

ec_commit_wait :: proc "contextless" (ec: ^Event_Count, expected_epoch: u32) {
   sync.futex_wait(&ec.epoch.val, expected_epoch)
    sync.atomic_sub_explicit(&ec.waiters.val, 1, .Relaxed)
}
