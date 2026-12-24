#pragma once
#include <stdint.h>

#define GSDX_MAGIC_V10      0x58445347u
#define GSDX_VERSION_V10    0x000A0000u

typedef enum : uint32_t {
    GSDX_BLK_VOLUMETRIC_24B = 1u << 0,
    GSDX_BLK_TEMPORAL_16B   = 1u << 1,
    GSDX_BLK_PARAMETRIC_BOM = 1u << 2,
    GSDX_BLK_SEMANTIC_BRAIN = 1u << 3,
    GSDX_BLK_UNIVERSAL_LENS = 1u << 4,
    GSDX_BLK_PQC_SIGNED     = 1u << 5
} GsdxOmniFlags;

// BLOCO 0 — HEADER MESTRE (256 BYTES EXATOS, ZERO PADDING OCULTO)
// Nota C-ABI/Swift 6: Swift ClangImporter suporta alinhamento de struct até 16 B (max_align_t);
// o alinhamento de blocos em 64 B no arquivo binário é garantido por align64 + mmap.
typedef struct __attribute__((aligned(16))) {
    // 0x00..0x3F (64 B)
    uint32_t magic;
    uint32_t version;
    uint32_t flags;
    uint32_t splat_count;
    uint64_t timestamp_ns;
    uint64_t crc64_xz;
    uint32_t parametric_count;
    uint32_t semantic_node_count;
    float    truthmode_u95_mm;
    float    shannon_entropy_bits;
    uint64_t operator_uuid_hash;
    uint64_t reserved_0;

    // 0x40..0x7F (64 B)
    uint64_t offset_splats_24b;
    uint64_t offset_temporal_16b;
    uint64_t offset_parametric_bom;
    uint64_t offset_semantic_brain;
    uint64_t offset_universal_lens;
    uint64_t offset_pqc_signature;
    uint64_t total_file_bytes;
    uint64_t parent_brain_link_hash;

    // 0x80..0xBF (64 B) — doubles primeiro para alinhamento estrito em 8 B
    double   geo_lat_lon_alt[3];
    float    zone_anchor_xyz_vac[4];
    float    j2000_quat_wxyz[4];
    float    scale_exponent_m;
    uint32_t active_lens_recipe_hash;

    // 0xC0..0xFF (64 B)
    float    world_transform_mat4[16];
} GsdxHeaderV10Omni;

// BLOCO 1 — SPLAT VOLUMÉTRICO ULTRA-LEVE (24 BYTES EXATOS)
typedef struct __attribute__((aligned(8))) {
    float    pos_xyz[3];
    uint16_t scale_fp16[3];
    uint8_t  rot_oct[2];
    uint8_t  rgba_sh0[4];
} GsdxSplat24B;

// BLOCO 2 — PRIMITIVA PARAMÉTRICA + ITEM DE BOM (64 BYTES EXATOS)
typedef struct __attribute__((aligned(16))) {
    uint32_t primitive_id;
    uint16_t primitive_type;
    uint16_t material_code;
    uint32_t flags;
    float    dimensions_mm[3];
    float    volume_cm3;
    float    estimated_mass_g;
    float    tolerance_mm;
    float    pose_xyz_quat[7];
} GsdxParametricItem64B;

_Static_assert(sizeof(GsdxHeaderV10Omni) == 256, "Header .GSDX v10-OMNI deve ter 256 bytes");
_Static_assert(sizeof(GsdxSplat24B) == 24, "Splat deve ter 24 bytes");
_Static_assert(sizeof(GsdxParametricItem64B) == 64, "Item parametrico deve ter 64 bytes");
