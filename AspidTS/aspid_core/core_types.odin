package aspid_core

import "core:mem"
import "core:sync"
import "core:thread"

#assert(size_of(uintptr) == 8)

NUM_PRIORITIES :: 3
EC_SPIN_BUDGET :: 64

Task_Priority :: enum u8 {
    High = 0,
    Med  = 1,
    Low  = 2,
}

Job_Flag :: enum u8 {
    Pinned,   // Выполнять строго на target_thread, не класть в stealable-дек
    Wake_All, // При попадании в дек разбудить всех воркеров (для широких задач)
}
Job_Flags :: bit_set[Job_Flag; u8]

Steal_Status :: enum {
    Empty,
    Ok,
    Abort,
}

MPSC_Status :: enum {
    Empty,
    Ok,
    Contended,
}

@(private)
Try_Get_Status :: enum {
    Empty,
    Ok,
    Retry,
}

// --- Выровненные примитивы кэш-линий ---

Cache_Line_I64 :: struct #align(64) {
    val: i64,
}
#assert(size_of(Cache_Line_I64) == 64)

Cache_Line_Futex :: struct #align(64) {
    val: sync.Futex,
}
#assert(size_of(Cache_Line_Futex) == 64)

Cache_Line_U32 :: struct #align(64) {
    val: u32,
}
#assert(size_of(Cache_Line_U32) == 64)

MPSC_Node :: struct {
    next: ^MPSC_Node,
}

Cache_Line_Node_Ptr :: struct #align(64) {
    ptr: ^MPSC_Node,
}
#assert(size_of(Cache_Line_Node_Ptr) == 64)

// --- Полиморфный дескриптор работы для ядра ---

Exec_Proc :: #type proc(core: ^Core_Scheduler, job: ^Job_Header, meta: u64, tid: i32)

// Должен размещаться первым полем (using job: Job_Header) в Task/Flow_Node
Job_Header :: struct {
    mpsc_node: MPSC_Node, // offset 0 для интрузивного MPSC
    exec_proc: Exec_Proc,
    priority:  Task_Priority,
    flags:     Job_Flags,
    init_meta: u64,
}
#assert(offset_of(Job_Header, mpsc_node) == 0)

Work_Item :: struct {
    job:  ^Job_Header,
    meta: u64,
}

@(private)
Work_Slot :: struct {
    w0: u64,
    w1: u64,
}
#assert(size_of(Work_Slot) == 16)

// --- Структуры планировщика ---

Chase_Lev_Deque :: struct {
    top:       Cache_Line_I64,
    bottom:    Cache_Line_I64,
    cap:       i64,
    mask:      i64,
    buffer:    []Work_Slot,
    allocator: mem.Allocator,
}

Event_Count :: struct {
    epoch:   Cache_Line_Futex,
    waiters: Cache_Line_U32,
}

MPSC_Queue :: struct {
    enqueue_tail: Cache_Line_Node_Ptr,
    dequeue_head: Cache_Line_Node_Ptr,
    stub:         MPSC_Node,
}

@(private)
Thread_Slot :: struct {
    deques:       [NUM_PRIORITIES]Chase_Lev_Deque,
    pinned_queue: MPSC_Queue,
}

@(private)
Worker_Start_Arg :: struct {
    core:      ^Core_Scheduler,
    thread_id: u32,
}

Core_Scheduler :: struct {
    threads:       []Thread_Slot,
    workers:       []^thread.Thread,
    worker_args:   []Worker_Start_Arg,
    num_threads:   u32,
    idle_ec:       Event_Count,
    completion_ec: Event_Count,
    shutting_down: u32,
    ext_rr:        u32,
    allocator:     mem.Allocator,
}

@(private)
pack_work_item :: #force_inline proc "contextless" (item: Work_Item) -> (u64, u64) {
    return u64(uintptr(item.job)), item.meta
}

@(private)
unpack_work_item :: #force_inline proc "contextless" (w0, w1: u64) -> Work_Item {
    return Work_Item{
        job  = (^Job_Header)(uintptr(w0)),
        meta = w1,
    }
}
