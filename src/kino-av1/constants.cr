module Kino::AV1
  # Core AV1 specification constants and lookup tables (AV1 Spec Sections 3, 5, 6, 7).
  module Constants
    NUM_REF_FRAMES       = 8
    REFS_PER_FRAME       = 7
    TOTAL_REFS_PER_FRAME = 8
    PRIMARY_REF_NONE     = 7

    # Reference frame indices
    NONE_FRAME    = -1
    INTRA_FRAME   =  0
    LAST_FRAME    =  1
    LAST2_FRAME   =  2
    LAST3_FRAME   =  3
    GOLDEN_FRAME  =  4
    BWDREF_FRAME  =  5
    ALTREF2_FRAME =  6
    ALTREF_FRAME  =  7

    # Segmentation
    MAX_SEGMENTS       = 8
    SEG_LVL_ALT_Q      = 0
    SEG_LVL_ALT_LF_Y_V = 1
    SEG_LVL_ALT_LF_Y_H = 2
    SEG_LVL_ALT_LF_U   = 3
    SEG_LVL_ALT_LF_V   = 4
    SEG_LVL_REF_FRAME  = 5
    SEG_LVL_SKIP       = 6
    SEG_LVL_GLOBALMV   = 7
    SEG_LVL_MAX        = 8

    SEG_FEATURE_BITS   = StaticArray[8, 6, 6, 6, 6, 3, 0, 0]
    SEG_FEATURE_SIGNED = StaticArray[true, true, true, true, true, false, false, false]
    SEG_FEATURE_MAX    = StaticArray[255, 63, 63, 63, 63, 7, 0, 0]

    # Tiles
    MAX_TILE_COLS  =   64
    MAX_TILE_ROWS  =   64
    MAX_TILE_WIDTH = 4096
    MAX_TILE_AREA  = 4096 * 2304

    # Interpolation filters
    EIGHTTAP_REGULAR = 0
    EIGHTTAP_SMOOTH  = 1
    EIGHTTAP_SHARP   = 2
    BILINEAR         = 3
    SWITCHABLE       = 4

    # TX modes
    ONLY_4X4        = 0
    TX_MODE_LARGEST = 1
    TX_MODE_SELECT  = 2

    # Loop restoration types
    RESTORE_NONE       = 0
    RESTORE_WIENER     = 1
    RESTORE_SGRPROJ    = 2
    RESTORE_SWITCHABLE = 3

    # Global motion types
    GM_IDENTITY    = 0
    GM_TRANSLATION = 1
    GM_ROTZOOM     = 2
    GM_AFFINE      = 3

    WARPEDMODEL_PREC_BITS   = 16
    GM_ALPHA_PREC_BITS      = 15
    GM_ABS_ALPHA_BITS       = 12
    GM_TRANS_PREC_BITS      =  6
    GM_ABS_TRANS_BITS       = 12
    GM_TRANS_ONLY_PREC_BITS =  3
    GM_ABS_TRANS_ONLY_BITS  =  9

    # Block sizes (AV1 Spec Section 6.4.2)
    BLOCK_4X4     =  0
    BLOCK_4X8     =  1
    BLOCK_8X4     =  2
    BLOCK_8X8     =  3
    BLOCK_8X16    =  4
    BLOCK_16X8    =  5
    BLOCK_16X16   =  6
    BLOCK_16X32   =  7
    BLOCK_32X16   =  8
    BLOCK_32X32   =  9
    BLOCK_32X64   = 10
    BLOCK_64X32   = 11
    BLOCK_64X64   = 12
    BLOCK_64X128  = 13
    BLOCK_128X64  = 14
    BLOCK_128X128 = 15
    BLOCK_4X16    = 16
    BLOCK_16X4    = 17
    BLOCK_8X32    = 18
    BLOCK_32X8    = 19
    BLOCK_16X64   = 20
    BLOCK_64X16   = 21
    BLOCK_SIZES   = 22
    BLOCK_INVALID = 22

    # Width and height in 4x4 MI units (log2)
    MI_WIDTH_LOG2 = StaticArray[
      0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4, 5, 5, 0, 2, 1, 3, 2, 4,
    ]
    MI_HEIGHT_LOG2 = StaticArray[
      0, 1, 0, 1, 2, 1, 2, 3, 2, 3, 4, 3, 4, 5, 4, 5, 2, 0, 3, 1, 4, 2,
    ]
    BLOCK_WIDTH = StaticArray[
      4, 4, 8, 8, 8, 16, 16, 16, 32, 32, 32, 64, 64, 64, 128, 128, 4, 16, 8, 32, 16, 64,
    ]
    BLOCK_HEIGHT = StaticArray[
      4, 8, 4, 8, 16, 8, 16, 32, 16, 32, 64, 32, 64, 128, 64, 128, 16, 4, 32, 8, 64, 16,
    ]
    # AV1 Spec Section 5.11.24 / dav1d_ymode_size_context:
    # 0: 4x4..4x16/16x4, 1: 8x8..8x32/32x8, 2: 16x16..16x64/64x16, 3: 32x32..128x128
    BLOCK_SIZE_GROUP = StaticArray[
      0, 0, 0, 1, 1, 1, 2, 2, 2, 3, 3, 3, 3, 3, 3, 3, 0, 0, 1, 1, 2, 2,
    ]

    # Partitions
    PARTITION_NONE   = 0
    PARTITION_HORZ   = 1
    PARTITION_VERT   = 2
    PARTITION_SPLIT  = 3
    PARTITION_HORZ_A = 4
    PARTITION_HORZ_B = 5
    PARTITION_VERT_A = 6
    PARTITION_VERT_B = 7
    PARTITION_HORZ_4 = 8
    PARTITION_VERT_4 = 9

    # Subsize lookup for square blocks (indexed by partition 0..9, bsize_sq_idx 0..5 for 4,8,16,32,64,128)
    # Using full bsize (0..21) for Partition_Subsize[partition][bsize]
    SUBSIZE_NONE   = StaticArray[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21]
    SUBSIZE_HORZ   = StaticArray[22, 22, 22, 2, 22, 22, 5, 22, 22, 8, 22, 22, 11, 22, 22, 14, 22, 22, 22, 22, 22, 22]
    SUBSIZE_VERT   = StaticArray[22, 22, 22, 1, 22, 22, 4, 22, 22, 7, 22, 22, 10, 22, 22, 13, 22, 22, 22, 22, 22, 22]
    SUBSIZE_SPLIT  = StaticArray[22, 22, 22, 0, 22, 22, 3, 22, 22, 6, 22, 22, 9, 22, 22, 12, 22, 22, 22, 22, 22, 22]
    SUBSIZE_HORZ_4 = StaticArray[22, 22, 22, 22, 22, 22, 17, 22, 22, 19, 22, 22, 21, 22, 22, 22, 22, 22, 22, 22, 22, 22]
    SUBSIZE_VERT_4 = StaticArray[22, 22, 22, 22, 22, 22, 16, 22, 22, 18, 22, 22, 20, 22, 22, 22, 22, 22, 22, 22, 22, 22]

    # Intra prediction modes
    DC_PRED       =  0
    V_PRED        =  1
    H_PRED        =  2
    D45_PRED      =  3
    D135_PRED     =  4
    D113_PRED     =  5
    D157_PRED     =  6
    D203_PRED     =  7
    D67_PRED      =  8
    SMOOTH_PRED   =  9
    SMOOTH_V_PRED = 10
    SMOOTH_H_PRED = 11
    PAETH_PRED    = 12
    UV_CFL_PRED   = 13

    # Inter prediction modes (same numbering as AV1 spec)
    NEARESTMV         = 13
    NEARMV            = 14
    GLOBALMV          = 15
    NEWMV             = 16
    NEAREST_NEARESTMV = 17
    NEAR_NEARMV       = 18
    NEAREST_NEWMV     = 19
    NEW_NEARESTMV     = 20
    NEAR_NEWMV        = 21
    NEW_NEARMV        = 22
    GLOBAL_GLOBALMV   = 23
    NEW_NEWMV         = 24

    # Nominal angles for directional intra modes (DC..D67)
    MODE_TO_ANGLE = StaticArray[0, 90, 180, 45, 135, 113, 157, 203, 67, 0, 0, 0, 0]

    # Filter intra modes
    FILTER_DC_PRED    = 0
    FILTER_V_PRED     = 1
    FILTER_H_PRED     = 2
    FILTER_D157_PRED  = 3
    FILTER_PAETH_PRED = 4

    # Transform sizes (AV1 Spec Section 6.4.2)
    TX_4X4       =  0
    TX_8X8       =  1
    TX_16X16     =  2
    TX_32X32     =  3
    TX_64X64     =  4
    TX_4X8       =  5
    TX_8X4       =  6
    TX_8X16      =  7
    TX_16X8      =  8
    TX_16X32     =  9
    TX_32X16     = 10
    TX_32X64     = 11
    TX_64X32     = 12
    TX_4X16      = 13
    TX_16X4      = 14
    TX_8X32      = 15
    TX_32X8      = 16
    TX_16X64     = 17
    TX_64X16     = 18
    TX_SIZES_ALL = 19

    TX_WIDTH = StaticArray[
      4, 8, 16, 32, 64, 4, 8, 8, 16, 16, 32, 32, 64, 4, 16, 8, 32, 16, 64,
    ]
    TX_HEIGHT = StaticArray[
      4, 8, 16, 32, 64, 8, 4, 16, 8, 32, 16, 64, 32, 16, 4, 32, 8, 64, 16,
    ]
    TX_WIDTH_LOG2 = StaticArray[
      2, 3, 4, 5, 6, 2, 3, 3, 4, 4, 5, 5, 6, 2, 4, 3, 5, 4, 6,
    ]
    TX_HEIGHT_LOG2 = StaticArray[
      2, 3, 4, 5, 6, 3, 2, 4, 3, 5, 4, 6, 5, 4, 2, 5, 3, 6, 4,
    ]
    TX_SIZE_SQR = StaticArray[
      0, 1, 2, 3, 4, 0, 0, 1, 1, 2, 2, 3, 3, 0, 0, 1, 1, 2, 2,
    ]
    TX_SIZE_SQR_UP = StaticArray[
      0, 1, 2, 3, 4, 1, 1, 2, 2, 3, 3, 4, 4, 2, 2, 3, 3, 4, 4,
    ]

    # Max TX size for each block size (0..21)
    MAX_TX_SIZE_RECT = StaticArray[
      TX_4X4,   # 4x4
      TX_4X8,   # 4x8
      TX_8X4,   # 8x4
      TX_8X8,   # 8x8
      TX_8X16,  # 8x16
      TX_16X8,  # 16x8
      TX_16X16, # 16x16
      TX_16X32, # 16x32
      TX_32X16, # 32x16
      TX_32X32, # 32x32
      TX_32X64, # 32x64
      TX_64X32, # 64x32
      TX_64X64, # 64x64
      TX_64X64, # 64x128
      TX_64X64, # 128x64
      TX_64X64, # 128x128
      TX_4X16,  # 4x16
      TX_16X4,  # 16x4
      TX_8X32,  # 8x32
      TX_32X8,  # 32x8
      TX_16X64, # 16x64
      TX_64X16, # 64x16
    ]

    # Split TX size (one level down)
    SPLIT_TX_SIZE = StaticArray[
      TX_4X4,   # TX_4X4
      TX_4X4,   # TX_8X8
      TX_8X8,   # TX_16X16
      TX_16X16, # TX_32X32
      TX_32X32, # TX_64X64
      TX_4X4,   # TX_4X8
      TX_4X4,   # TX_8X4
      TX_8X8,   # TX_8X16
      TX_8X8,   # TX_16X8
      TX_16X16, # TX_16X32
      TX_16X16, # TX_32X16
      TX_32X32, # TX_32X64
      TX_32X32, # TX_64X32
      TX_4X8,   # TX_4X16
      TX_8X4,   # TX_16X4
      TX_8X16,  # TX_8X32
      TX_16X8,  # TX_32X8
      TX_16X32, # TX_16X64
      TX_32X16, # TX_64X16
    ]

    # Max TX depth per block size (AV1 Spec Section 5.11.45)
    MAX_TX_DEPTH = StaticArray[
      0, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 2, 2, 2, 2,
    ]

    # Transform types (AV1 Spec Section 6.4.2)
    DCT_DCT           =  0
    ADST_DCT          =  1
    DCT_ADST          =  2
    ADST_ADST         =  3
    FLIPADST_DCT      =  4
    DCT_FLIPADST      =  5
    FLIPADST_FLIPADST =  6
    ADST_FLIPADST     =  7
    FLIPADST_ADST     =  8
    IDTX              =  9
    V_DCT             = 10
    H_DCT             = 11
    V_ADST            = 12
    H_ADST            = 13
    V_FLIPADST        = 14
    H_FLIPADST        = 15

    # TX sets
    TX_SET_DCTONLY = 0
    TX_SET_INTRA_1 = 1
    TX_SET_INTRA_2 = 2
    TX_SET_INTER_1 = 3
    TX_SET_INTER_2 = 4
    TX_SET_INTER_3 = 5

    # Motion modes
    SIMPLE_TRANSLATION = 0
    OBMC_CAUSAL        = 1
    LOCALWARP          = 2

    # Compound types
    COMPOUND_AVERAGE  = 0
    COMPOUND_WEDGE    = 1
    COMPOUND_DIFFWTD  = 2
    COMPOUND_DISTANCE = 3

    # 8-bit DC quantization lookup table (AV1 Spec Section 7.12.1)
    DC_QLOOKUP_8 = StaticArray[
      4, 8, 8, 9, 10, 11, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19,
      20, 21, 22, 23, 24, 25, 26, 26, 27, 28, 29, 30, 31, 32, 32, 33,
      34, 35, 36, 37, 38, 38, 39, 40, 41, 42, 43, 43, 44, 45, 46, 47,
      48, 48, 49, 50, 51, 52, 53, 53, 54, 55, 56, 57, 57, 58, 59, 60,
      61, 62, 62, 63, 64, 65, 66, 66, 67, 68, 69, 70, 70, 71, 72, 73,
      74, 74, 75, 76, 77, 78, 78, 79, 80, 81, 81, 82, 83, 84, 85, 85,
      87, 88, 90, 92, 93, 95, 96, 98, 99, 101, 102, 104, 105, 107, 108, 110,
      111, 113, 114, 116, 117, 118, 120, 121, 123, 125, 127, 129, 131, 134, 136, 138,
      140, 142, 144, 146, 148, 150, 152, 154, 156, 158, 161, 164, 166, 169, 172, 174,
      177, 180, 182, 185, 187, 190, 192, 195, 199, 202, 205, 208, 211, 214, 217, 220,
      223, 226, 230, 233, 237, 240, 243, 247, 250, 253, 257, 261, 265, 269, 272, 276,
      280, 284, 288, 292, 296, 300, 304, 309, 313, 317, 322, 326, 330, 335, 340, 344,
      349, 354, 359, 364, 369, 374, 379, 384, 389, 395, 400, 406, 411, 417, 423, 429,
      435, 441, 447, 454, 461, 467, 475, 482, 489, 497, 505, 513, 522, 530, 539, 549,
      559, 569, 579, 590, 602, 614, 626, 640, 654, 668, 684, 700, 717, 736, 755, 775,
      796, 819, 843, 869, 896, 925, 955, 988, 1022, 1058, 1098, 1139, 1184, 1232, 1282, 1336,
    ]

    # 8-bit AC quantization lookup table (AV1 Spec Section 7.12.1)
    AC_QLOOKUP_8 = StaticArray[
      4, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22,
      23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35, 36, 37, 38,
      39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54,
      55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 65, 66, 67, 68, 69, 70,
      71, 72, 73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86,
      87, 88, 89, 90, 91, 92, 93, 94, 95, 96, 97, 98, 99, 100, 101, 102,
      104, 106, 108, 110, 112, 114, 116, 118, 120, 122, 124, 126, 128, 130, 132, 134,
      136, 138, 140, 142, 144, 146, 148, 150, 152, 155, 158, 161, 164, 167, 170, 173,
      176, 179, 182, 185, 188, 191, 194, 197, 200, 203, 207, 211, 215, 219, 223, 227,
      231, 235, 239, 243, 247, 251, 255, 260, 265, 270, 275, 280, 285, 290, 295, 300,
      305, 311, 317, 323, 329, 335, 341, 347, 353, 359, 366, 373, 380, 387, 394, 401,
      408, 416, 424, 432, 440, 448, 456, 465, 474, 483, 492, 501, 510, 520, 530, 540,
      550, 560, 571, 582, 593, 604, 615, 627, 639, 651, 663, 676, 689, 702, 715, 729,
      743, 757, 771, 786, 801, 816, 832, 848, 864, 881, 898, 915, 933, 951, 969, 988,
      1007, 1026, 1046, 1066, 1087, 1108, 1129, 1151, 1173, 1196, 1219, 1243, 1267, 1292, 1317, 1343,
      1369, 1396, 1423, 1451, 1479, 1508, 1537, 1567, 1597, 1628, 1660, 1692, 1725, 1759, 1793, 1828,
    ]

    # Helper: clamp integer to [lo, hi]
    @[AlwaysInline]
    def self.clamp(v : Int32, lo : Int32, hi : Int32) : Int32
      v < lo ? lo : (v > hi ? hi : v)
    end

    # Helper: round2(x, n) = (x + (1 << (n - 1))) >> n for n > 0, else x
    @[AlwaysInline]
    def self.round2(x : Int32, n : Int32) : Int32
      return x if n == 0
      (x + (1 << (n - 1))) >> n
    end

    # Helper: round2_signed(x, n) = x >= 0 ? round2(x, n) : -round2(-x, n)
    @[AlwaysInline]
    def self.round2_signed(x : Int32, n : Int32) : Int32
      x >= 0 ? round2(x, n) : -round2(-x, n)
    end

    # Helper: tile_log2(blk_size, target) (AV1 Spec Section 5.9.15)
    def self.tile_log2(blk_size : Int32, target : Int32) : Int32
      k = 0
      while (blk_size << k) < target
        k += 1
      end
      k
    end

    # Helper: get_relative_dist(a, b, order_hint_bits, enable_order_hint) (AV1 Spec Section 5.9.3)
    def self.get_relative_dist(a : Int32, b : Int32, order_hint_bits : Int32, enable_order_hint : Bool) : Int32
      return 0 unless enable_order_hint
      diff = a - b
      m = 1 << (order_hint_bits - 1)
      (diff & (m - 1)) - (diff & m)
    end

    # Helper: subsampled block size for chroma (4:2:0)
    def self.subsampled_bsize(bsize : Int32, subsampling_x : Int32, subsampling_y : Int32) : Int32
      return bsize if subsampling_x == 0 && subsampling_y == 0
      # 4:2:0 lookup table (subsampling_x == 1 && subsampling_y == 1)
      case bsize
      when BLOCK_4X4, BLOCK_4X8, BLOCK_8X4, BLOCK_8X8 then BLOCK_4X4
      when BLOCK_8X16                                 then BLOCK_4X8
      when BLOCK_16X8                                 then BLOCK_8X4
      when BLOCK_16X16                                then BLOCK_8X8
      when BLOCK_16X32                                then BLOCK_8X16
      when BLOCK_32X16                                then BLOCK_16X8
      when BLOCK_32X32                                then BLOCK_16X16
      when BLOCK_32X64                                then BLOCK_16X32
      when BLOCK_64X32                                then BLOCK_32X16
      when BLOCK_64X64                                then BLOCK_32X32
      when BLOCK_64X128                               then BLOCK_32X64
      when BLOCK_128X64                               then BLOCK_64X32
      when BLOCK_128X128                              then BLOCK_64X64
      when BLOCK_4X16                                 then BLOCK_4X8
      when BLOCK_16X4                                 then BLOCK_8X4
      when BLOCK_8X32                                 then BLOCK_4X16
      when BLOCK_32X8                                 then BLOCK_16X4
      when BLOCK_16X64                                then BLOCK_8X32
      when BLOCK_64X16                                then BLOCK_32X8
      else                                                 BLOCK_4X4
      end
    end
  end
end
