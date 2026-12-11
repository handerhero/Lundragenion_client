package aspid_flow

import "core:mem"
import "core:sync"
import core "../aspid_core"

NODE_IDLE      :: u32(0)
NODE_SCHEDULED :: u32(1)
NODE_RUNNING   :: u32(2)
NODE_RECHECK   :: u32(3)

Node_Step_Proc :: #type proc(net: ^Flow_Network, node: ^Flow_Node, thread_num: u32)

Flow_Network :: struct {
    core:      ^core.Core_Scheduler,
    stopped:   u32,
    allocator: mem.Allocator,
}

// Ограниченное SPSC-ребро между двумя узлами (буфер данных + обратный кредит)
Flow_Edge :: struct {
    head:    core.Cache_Line_I64, // Читается и пишется потребителем (dst)
    tail:    core.Cache_Line_I64, // Читается и пишется производителем (src)
    cap:     i64,
    mask:    i64,
    slots:   []u64, // Полезная нагрузка (индекс в пуле буферов, rawptr или значение)
    src:     ^Flow_Node,
    dst:     ^Flow_Node,
    src_bit: u64,
    dst_bit: u64,
}

Flow_Atomics :: struct #align(64) {
    in_ready_mask:   u64,
    out_credit_mask: u64,
    exec_state:      u32,
}
#assert(size_of(Flow_Atomics) == 64)

Flow_Node :: struct {
    using job:    core.Job_Header, // offset 0
    req_in_mask:  u64,
    req_out_mask: u64,
    in_edges:     [64]^Flow_Edge,
    out_edges:    [64]^Flow_Edge,
    home_thread:  u32,
    batch_budget: u32,
    step_proc:    Node_Step_Proc,
    user_data:    rawptr,
    atomics:      Flow_Atomics,
    net:          ^Flow_Network,
}
#assert(offset_of(Flow_Node, job) == 0)

flow_net_init :: proc "contextless" (net: ^Flow_Network, c: ^core.Core_Scheduler) {
    net.core = c
    net.allocator = core.core_allocator(c)
    sync.atomic_store_explicit(&net.stopped, 0, .Relaxed)
}

flow_node_init :: proc "contextless" (
    net: ^Flow_Network,
    node: ^Flow_Node,
    step_proc: Node_Step_Proc,
    home_thread: u32,
    batch_budget: u32 = 16,
    priority: core.Task_Priority = .Med,
    user_data: rawptr = nil,
) {
    node.mpsc_node = {}
    node.exec_proc = flow_node_exec
    node.priority = priority
    node.flags = {} // Без .Pinned: сохраняет привязку к home_thread, но разрешает work-stealing
    node.init_meta = 0

    node.req_in_mask = 0
    node.req_out_mask = 0
    node.in_edges = {}
    node.out_edges = {}

    // Если потоков > 1, предпочитаем воркеров (1..N-1), чтобы не ждать Main-потока
    n := core.core_num_threads(net.core)
    if n > 1 && (home_thread % n) == 0 {
        node.home_thread = 1
    } else {
        node.home_thread = home_thread % n
    }
    node.batch_budget = max(u32(1), batch_budget)
    node.step_proc = step_proc
    node.user_data = user_data
    node.net = net

    sync.atomic_store_explicit(&node.atomics.in_ready_mask, 0, .Relaxed)
    sync.atomic_store_explicit(&node.atomics.out_credit_mask, 0, .Relaxed)
    sync.atomic_store_explicit(&node.atomics.exec_state, NODE_IDLE, .Relaxed)
}

// Соединяет выходной слот `src_idx` узла `src` со входным слотом `dst_idx` узла `dst`.
// Начальное состояние: данных нет (in_ready=0), место есть (out_credit=1).
flow_net_connect :: proc(
    net: ^Flow_Network,
    edge: ^Flow_Edge,
    capacity: int,
    src: ^Flow_Node,
    src_slot_idx: uint,
    dst: ^Flow_Node,
    dst_slot_idx: uint,
) -> bool {
    if capacity <= 0 || (capacity & (capacity - 1)) != 0 {
        return false
    }
    if src_slot_idx >= 64 || dst_slot_idx >= 64 {
        return false
    }
    slots, err := make([]u64, capacity, net.allocator)
    if err != .None {
        return false
    }

    src_bit := u64(1) << src_slot_idx
    dst_bit := u64(1) << dst_slot_idx

    sync.atomic_store_explicit(&edge.head.val, 0, .Relaxed)
    sync.atomic_store_explicit(&edge.tail.val, 0, .Relaxed)
    edge.cap = i64(capacity)
    edge.mask = i64(capacity - 1)
    edge.slots = slots
    edge.src = src
    edge.dst = dst
    edge.src_bit = src_bit
    edge.dst_bit = dst_bit

    src.out_edges[src_slot_idx] = edge
    src.req_out_mask |= src_bit
    sync.atomic_or_explicit(&src.atomics.out_credit_mask, src_bit, .Relaxed)

    dst.in_edges[dst_slot_idx] = edge
    dst.req_in_mask |= dst_bit
    return true
}

flow_edge_destroy :: proc(net: ^Flow_Network, edge: ^Flow_Edge) {
    delete(edge.slots, net.allocator)
    edge.slots = nil
}

// Внешний или ручной запуск узла (например, для генераторов-источников без входных рёбер)
flow_node_kick :: proc(net: ^Flow_Network, node: ^Flow_Node) {
    flow_node_try_fire(net.core, node)
}

// --- Операции с SPSC-рёбрами и граничным переключением битовых масок ---

flow_edge_push :: proc(net: ^Flow_Network, edge: ^Flow_Edge, val: u64) -> bool {
    t := sync.atomic_load_explicit(&edge.tail.val, .Relaxed)
    h := sync.atomic_load_explicit(&edge.head.val, .Acquire)
    if t - h >= edge.cap {
        return false
    }

    edge.slots[t & edge.mask] = val
    new_t := t + 1
    sync.atomic_store_explicit(&edge.tail.val, new_t, .Release)
    sync.atomic_thread_fence(.Seq_Cst)

    // Если буфер заполнился — снимаем бит кредита у src с перепроверкой (защита Деккера)
    h_after := sync.atomic_load_explicit(&edge.head.val, .Seq_Cst)
    if new_t - h_after >= edge.cap {
        sync.atomic_and_explicit(&edge.src.atomics.out_credit_mask, ~edge.src_bit, .Seq_Cst)
        h2 := sync.atomic_load_explicit(&edge.head.val, .Seq_Cst)
        if new_t - h2 < edge.cap {
            sync.atomic_or_explicit(&edge.src.atomics.out_credit_mask, edge.src_bit, .Seq_Cst)
            flow_node_try_fire(net.core, edge.src)
        }
    }

    // Если до записи буфер был пуст — выставляем бит готовности у dst
    if t == h || t == h_after {
        sync.atomic_or_explicit(&edge.dst.atomics.in_ready_mask, edge.dst_bit, .Seq_Cst)
        flow_node_try_fire(net.core, edge.dst)
    }
    return true
}

flow_edge_pop :: proc(net: ^Flow_Network, edge: ^Flow_Edge) -> (u64, bool) {
    h := sync.atomic_load_explicit(&edge.head.val, .Relaxed)
    t := sync.atomic_load_explicit(&edge.tail.val, .Acquire)
    if h >= t {
        return 0, false
    }

    val := edge.slots[h & edge.mask]
    new_h := h + 1
    sync.atomic_store_explicit(&edge.head.val, new_h, .Release)
    sync.atomic_thread_fence(.Seq_Cst)

    // Если буфер опустел — снимаем бит готовности у dst с перепроверкой
    t_after := sync.atomic_load_explicit(&edge.tail.val, .Seq_Cst)
    if new_h >= t_after {
        sync.atomic_and_explicit(&edge.dst.atomics.in_ready_mask, ~edge.dst_bit, .Seq_Cst)
        t2 := sync.atomic_load_explicit(&edge.tail.val, .Seq_Cst)
        if new_h < t2 {
            sync.atomic_or_explicit(&edge.dst.atomics.in_ready_mask, edge.dst_bit, .Seq_Cst)
            flow_node_try_fire(net.core, edge.dst)
        }
    }

    // Если до чтения буфер был полон — выдаём кредит src
    if (t - h >= edge.cap) || (t_after - h >= edge.cap) {
        sync.atomic_or_explicit(&edge.src.atomics.out_credit_mask, edge.src_bit, .Seq_Cst)
        flow_node_try_fire(net.core, edge.src)
    }
    return val, true
}

// --- Логика готовности и конечный автомат пере-взведения узла ---

@(private)
is_fireable_masks :: #force_inline proc "contextless" (node: ^Flow_Node) -> bool {
    in_m  := sync.atomic_load_explicit(&node.atomics.in_ready_mask, .Seq_Cst)
    out_m := sync.atomic_load_explicit(&node.atomics.out_credit_mask, .Seq_Cst)
    return ((in_m & node.req_in_mask) == node.req_in_mask) &&
    ((out_m & node.req_out_mask) == node.req_out_mask)
}

@(private)
node_can_fire_exact :: proc "contextless" (node: ^Flow_Node) -> bool {
    // Быстрая проверка по маскам + самовосстановление, если гонка оставила ложный бит
    if !is_fireable_masks(node) {
        return false
    }
    req_in := node.req_in_mask
    for req_in != 0 {
        idx := intrinsics_ctz64(req_in)
        req_in &= req_in - 1
        e := node.in_edges[idx]
        if sync.atomic_load_explicit(&e.tail.val, .Acquire) <= sync.atomic_load_explicit(&e.head.val, .Relaxed) {
            return false
        }
    }
    req_out := node.req_out_mask
    for req_out != 0 {
        idx := intrinsics_ctz64(req_out)
        req_out &= req_out - 1
        e := node.out_edges[idx]
        if sync.atomic_load_explicit(&e.tail.val, .Relaxed) - sync.atomic_load_explicit(&e.head.val, .Acquire) >= e.cap {
            return false
        }
    }
    return true
}

@(private)
intrinsics_ctz64 :: #force_inline proc "contextless" (x: u64) -> u64 {
    // Для Odin: можно заменить на intrinsics.count_trailing_zeros(x)
    v := x
    idx: u64 = 0
    for (v & 1) == 0 {
        v >>= 1
        idx += 1
    }
    return idx
}

@(private)
flow_node_try_fire :: proc(c: ^core.Core_Scheduler, node: ^Flow_Node) {
    if sync.atomic_load_explicit(&node.net.stopped, .Acquire) == 1 {
        return
    }
    if !is_fireable_masks(node) {
        return
    }

    for {
        state := sync.atomic_load_explicit(&node.atomics.exec_state, .Acquire)
        switch state {
            case NODE_IDLE:
                if _, ok := sync.atomic_compare_exchange_strong_explicit(
                    &node.atomics.exec_state, NODE_IDLE, NODE_SCHEDULED, .Acq_Rel, .Relaxed,
                ); ok {
                    caller_tid := core.core_current_thread_id(c)
                    if caller_tid == i32(node.home_thread) {
                        if !core.core_push_deque(c, caller_tid, node.priority, &node.job, 0, false) {
                            core.core_push_to_thread(c, node.home_thread, &node.job, 0)
                        }
                    } else {
                        core.core_push_to_thread(c, node.home_thread, &node.job, 0)
                    }
                    return
                }
            case NODE_SCHEDULED:
                return
            case NODE_RUNNING:
                if _, ok := sync.atomic_compare_exchange_strong_explicit(
                    &node.atomics.exec_state, NODE_RUNNING, NODE_RECHECK, .Acq_Rel, .Relaxed,
                ); ok {
                    return
                }
            case NODE_RECHECK:
                return
        }
    }
}

@(private)
flow_node_exec :: proc(c: ^core.Core_Scheduler, job: ^core.Job_Header, meta: u64, my_tid: i32) {
    node := (^Flow_Node)(job)
    net := node.net

    for _ in 0 ..< node.batch_budget {
        if sync.atomic_load_explicit(&net.stopped, .Acquire) == 1 {
            break
        }
        sync.atomic_store_explicit(&node.atomics.exec_state, NODE_RUNNING, .Seq_Cst)

        if !node_can_fire_exact(node) {
            break
        }
        if node.step_proc != nil {
            exec_tid := my_tid >= 0 ? u32(my_tid) : 0
            node.step_proc(net, node, exec_tid)
        }
    }

    for {
        state := sync.atomic_load_explicit(&node.atomics.exec_state, .Acquire)
        if state == NODE_RECHECK {
            if sync.atomic_load_explicit(&net.stopped, .Acquire) == 1 {
                if _, ok := sync.atomic_compare_exchange_strong_explicit(
                    &node.atomics.exec_state, NODE_RECHECK, NODE_IDLE, .Seq_Cst, .Relaxed,
                ); ok {
                    return
                }
                continue
            }
            if _, ok := sync.atomic_compare_exchange_strong_explicit(
                &node.atomics.exec_state, NODE_RECHECK, NODE_SCHEDULED, .Seq_Cst, .Relaxed,
            ); ok {
                if !core.core_push_work(c, &node.job, 0, false, my_tid) {
                    core.core_push_to_thread(c, node.home_thread, &node.job, 0)
                }
                return
            }
        } else {
            if sync.atomic_load_explicit(&net.stopped, .Acquire) == 0 && node_can_fire_exact(node) {
                if _, ok := sync.atomic_compare_exchange_strong_explicit(
                    &node.atomics.exec_state, NODE_RUNNING, NODE_SCHEDULED, .Seq_Cst, .Relaxed,
                ); ok {
                    if !core.core_push_work(c, &node.job, 0, false, my_tid) {
                        core.core_push_to_thread(c, node.home_thread, &node.job, 0)
                    }
                    return
                }
            } else {
                if _, ok := sync.atomic_compare_exchange_strong_explicit(
                    &node.atomics.exec_state, NODE_RUNNING, NODE_IDLE, .Seq_Cst, .Relaxed,
                ); ok {
                    return
                }
            }
        }
    }
}
