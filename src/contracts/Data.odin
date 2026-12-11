package contracts

// --- Блоки, теги и схема ---
Block        :: u16
Tag_Id       :: distinct u8
Component_Id :: distinct u16
Category_Id  :: distinct u16

MAX_TAGS :: 128
Tag_Mask :: [MAX_TAGS / 64]u64

Hot_Block_Props :: struct {
    tags:        Tag_Mask,
    light_emit:  u8,
    light_block: u8,
    mesh_pass:   Mesh_Pass,
}

Block_Core_Ids :: struct {
    air, stone, dirt, grass, sand, snow, water: Block,
}

Block_Core_Tags :: struct {
    solid, opaque, liquid, falling, flammable, climbable, replaceable, light_source: Tag_Id,
}

Blocks_Read_View :: struct {
    hot:       []Hot_Block_Props,
    core_ids:  Block_Core_Ids,
    core_tags: Block_Core_Tags,
}

// --- Чанки и квантовое пространство ---
// Добавить в contracts (слой Data, без исполняемого кода):
TILE_EDGE         :: 4
BLOCKS_PER_TILE   :: TILE_EDGE * TILE_EDGE * TILE_EDGE // 64
CHUNK_EDGE        :: 32
CHUNK_SHIFT       :: 5
CHUNK_MASK        :: i64(CHUNK_EDGE - 1)
CHUNK_BLOCK_COUNT :: CHUNK_EDGE * CHUNK_EDGE * CHUNK_EDGE

QUANT_SHIFT       :: 40
QUANTS_PER_BLOCK  :: i64(1) << QUANT_SHIFT
BLOCKS_PER_QUANT  :: 1.0 / f64(QUANTS_PER_BLOCK)

WORLD_MIN_CHUNK_Y :: -1023
WORLD_MAX_CHUNK_Y :: 1024

Quant_Pos   :: [4]i64
Chunk_Coord :: [4]i32

Block_Lookup_View :: struct {
    names:   []string,
    by_name: map[string]Block,
}

// --- Инвентарь и статы ---
INVENTORY_HOTBAR_SLOTS :: 9
INVENTORY_MAIN_SLOTS   :: 27
INVENTORY_TOTAL_SLOTS  :: INVENTORY_HOTBAR_SLOTS + INVENTORY_MAIN_SLOTS

Inventory_Action :: enum u8 {
    Swap_Or_Merge = 0,
    Split_Half    = 1,
    Drop          = 2,
}

Item_Slot :: struct #packed {
    item_id:    u16,
    count:      u16,
    durability: u16,
    meta:       u16,
}

Inventory :: struct {
    selected_slot: u8,
    slots:         [INVENTORY_TOTAL_SLOTS]Item_Slot,
}

Entity :: distinct u32

Entity_Stats :: struct {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

DEFAULT_ENTITY_STATS :: Entity_Stats{
    hp = 100, max_hp = 100,
    stamina = 100, max_stamina = 100,
    hunger = 100, max_hunger = 100,
    oxygen = 100, max_oxygen = 100,
    level = 1, xp = 0,
}

Player_Stats :: struct #packed {
    hp, max_hp:           f32,
    stamina, max_stamina: f32,
    hunger, max_hunger:   f32,
    oxygen, max_oxygen:   f32,
    level:                u16,
    xp:                   u32,
}

Mesh_Pass :: enum u8 {
    Opaque = 0,
    Transp = 1,
    Blend  = 2,
}

