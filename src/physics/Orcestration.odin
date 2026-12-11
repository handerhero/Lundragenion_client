package physics
import "../ecs"
// Создаёт сущность на клиенте. pos и size — в блоках (f64).
spawn_body :: proc(w: ^ecs.World, pos: [3]f64, size: [3]f64) -> ecs.Entity {
    e := ecs.create_entity(w)
    blk, lane, _ := ecs.entity_lane(w, e)
    w.positions[blk].x[lane], w.positions[blk].y[lane], w.positions[blk].z[lane] = pos[0], pos[1], pos[2]
    w.aabbs[blk].x[lane] = size[0]
    w.aabbs[blk].y[lane] = size[1]
    w.aabbs[blk].z[lane] = size[2]
    return e
}