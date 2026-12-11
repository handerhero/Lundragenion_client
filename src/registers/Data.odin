package registers

import "core:encoding/json"
import ct "../contracts"

// Алиасы общих контрактов (совпадают по типу с остальными ветками)
Block           :: ct.Block
Tag_Id          :: ct.Tag_Id
Component_Id    :: ct.Component_Id
Category_Id     :: ct.Category_Id
MAX_TAGS        :: ct.MAX_TAGS
Tag_Mask        :: ct.Tag_Mask
Hot_Block_Props :: ct.Hot_Block_Props
Block_Core_Ids  :: ct.Block_Core_Ids
Block_Core_Tags :: ct.Block_Core_Tags
Blocks_Read_View :: ct.Blocks_Read_View
Mesh_Pass :: ct.Mesh_Pass

Item   :: distinct u16
Spell  :: distinct u16
Potion :: distinct u16

Block_Kind :: enum u8 {
    Default, Rock, Soil, Sand, Ice, Liquid, Ore, Metal, Gem, Log, Planks, Leaves, Plant, Plant_Block, Glass, Construction,
}

@(rodata)
KIND_NAMES := [Block_Kind]string{
    .Default      = "default",
    .Rock         = "rock",
    .Soil         = "soil",
    .Sand         = "sand",
    .Ice          = "ice",
    .Liquid       = "liquid",
    .Ore          = "ore",
    .Metal        = "metal",
    .Gem          = "gem",
    .Log          = "log",
    .Planks       = "planks",
    .Leaves       = "leaves",
    .Plant        = "plant",
    .Plant_Block  = "plant_block",
    .Glass        = "glass",
    .Construction = "construction",
}

MAX_ENTITY_DEFAULT :: 1 << 16
MAX_COMPONENTS     :: 1024
MAX_CATEGORIES     :: 4096

NONE_INDEX :: max(u32)

Physics_Props :: struct {
    tags:     Tag_Mask,
    hardness: f32,
    density:  f32,
    friction: f32,
}

Light_Props :: struct {
    emit:  u8,
    block: u8,
}

Render_Props :: struct {
    color: [3]u8,
    alpha: u8,
}

Error_Kind :: enum u8 {
    None = 0,
    Invalid_Name,
    Capacity_Exceeded,
    Not_Found,
    Duplicate_Entry,
    Invalid_Syntax,
    Unknown_Key,
    Invalid_Type,
    Validation_Failed,
    IO_Failed,
    Core_Verify_Failed,
    Palette_Corrupted,
}

Error :: struct {
    kind:    Error_Kind,
    subject: string,
    field:   string,
}

Id_Registry :: struct($Id: typeid) {
    names:     [dynamic]string,
    by_name:   map[string]Id,
    max_count: int,
}

Sparse_Pool :: struct($T: typeid) {
    sparse:      [dynamic]u32,
    dense_ids:   [dynamic]u32,
    data:        [dynamic]T,
    is_explicit: [dynamic]bool,
    cat_has:     [dynamic]bool,
    cat_data:    [dynamic]T,
}

Pool_Ops :: struct {
    user_patch:    rawptr,
    user_validate: rawptr,

    find_entry:   #type proc "contextless" (pool: rawptr, id: u32) -> (ptr: rawptr, is_explicit: bool),
    find_cat:     #type proc "contextless" (pool: rawptr, cat: Category_Id) -> rawptr,
    set_explicit: #type proc "contextless" (pool: rawptr, id: u32, explicit: bool),
    copy_val:     #type proc "contextless" (dst, src: rawptr),
    patch_json:   #type proc "contextless" (dst, fn: rawptr, val: json.Value, tag_reg: ^Id_Registry(Tag_Id), ctx_name: string) -> Error,
    validate_all: #type proc "contextless" (pool, fn: rawptr, names: []string) -> Error,
}

Pool_Mem :: struct {
    alloc_entry: #type proc(pool: rawptr, id: u32) -> (dst: rawptr, ok: bool),
    alloc_cat:   #type proc(pool: rawptr, cat: Category_Id) -> (dst: rawptr, ok: bool),
    destroy:     #type proc(pool: rawptr),
}

Any_Pool :: struct {
    id:       Component_Id,
    name:     string,
    json_key: string,
    type:     typeid,
    impl:     rawptr,
    mem:      Pool_Mem,
    ops:      Pool_Ops,
}

Props_Registry :: struct($Id: typeid) {
    categories:   Id_Registry(Category_Id),
    entry_cats:   [dynamic][dynamic]Category_Id,
    pools:        [dynamic]Any_Pool,
    pool_by_name: map[string]Component_Id,
    pool_by_type: map[typeid]Component_Id,
    pool_by_key:  map[string]Component_Id,
}

Registry :: struct($Id: typeid) {
    ids:   Id_Registry(Id),
    props: Props_Registry(Id),
}

Blocks_State :: struct {
    blocks:    Registry(Block),
    tags:      Id_Registry(Tag_Id),
    hot:       [dynamic]Hot_Block_Props,
    core_ids:  Block_Core_Ids,
    core_tags: Block_Core_Tags,
}

Blocks_Init_Config :: struct {
    palette_path:      string,
    tags_palette_path: string,
}

Scratch_Strings :: struct {
    items: [dynamic]string,
    owned: bool,
}

Id_Set :: struct {
    items: map[u32]struct{},
}