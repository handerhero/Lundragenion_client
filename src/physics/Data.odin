package physics

import ck "../chunk"
import ct "../contracts"

CHUNK_SHIFT       :: 5
CHUNK_EDGE_BLOCKS :: 1 << CHUNK_SHIFT // 32

AIR_HORIZ_DRAG :: 1.8 // 1/с — гасит лишний горизонтальный импульс в воздухе (не трогая падение по Y)
DEFAULT_GRAVITY           :: f64(19.0)
DEFAULT_TERMINAL_VELOCITY :: f64(60.0)
DEFAULT_GROUND_FRICTION   :: f64(12.0)
DEFAULT_AIR_CONTROL       :: f64(0.3)
DEFAULT_JUMP_SPEED        :: f64(7.0)

PHYSICS_RATE                :: 60
PHYSICS_DT                  :: 1.0 / PHYSICS_RATE
MAX_PHYSICS_STEPS_PER_FRAME :: 5

EPS         :: 1e-9
SKIN        :: 1e-6
MAX_SUBSTEP :: 0.5

FLAG_ON_GROUND :: 1 << 0
FLAG_IS_STATIC :: 1 << 1
FLAG_IN_SOLID  :: 1 << 2
FLAG_FLYING    :: 1 << 3

DEFAULT_WALK_SPEED     :: f64(4.3)
DEFAULT_RUN_SPEED      :: f64(7.2)
DEFAULT_FLY_SPEED      :: f64(12.0)
DEFAULT_FLY_FAST_SPEED :: f64(28.0)
DEFAULT_FLY_ACCEL      :: f64(60.0)
DEFAULT_FLY_DRAG       :: f64(8.0)
DEFAULT_EYE_HEIGHT     :: f64(1.62)

Sim_Params :: struct {
    gravity:           f64,
    terminal_velocity: f64,
    ground_friction:   f64,
    air_control:       f64,
    air_horiz_drag:    f64,
    jump_speed:        f64,
}

Body :: struct {
    origin: [3]i32,
    pos:    [3]f64,
    vel:    [3]f64,
    size:   [3]f64,
    flags:  u32,
}

Human_aabb :: [3]f64{0.6, 1.8, 0.6}

Solid_World :: struct {
    store:            ^ck.Chunk_Store,
    blocks:           ct.Blocks_Read_View, // read-only срез из Contracts (заполняется из Spine)
    min_chunk_y:      i32,
    max_chunk_y:      i32,
    touched_unloaded: bool,
    cache_valid:      bool,
    cache_coord:      ck.Chunk_Coord,
    cache_hdr:        ^ck.Chunk_Header,
}