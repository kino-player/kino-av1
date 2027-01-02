module Kino::AV1
  # Mutable per-tile / per-frame CDF context backed by a flat `Slice(UInt16)`.
  class CdfContext
    include CdfTables

    # Maps AV1 Spec BlockSize (0=4x4 .. 21=64x16) to dav1d BlockSize (0=128x128 .. 21=4x4)
    # used in use_filter_intra, motion_mode, and obmc CDF tables.
    SPEC_BS_TO_DAV1D = StaticArray[
      21, # BLOCK_4X4     -> BS_4x4
      20, # BLOCK_4X8     -> BS_4x8
      18, # BLOCK_8X4     -> BS_8x4
      17, # BLOCK_8X8     -> BS_8x8
      16, # BLOCK_8X16    -> BS_8x16
      13, # BLOCK_16X8    -> BS_16x8
      12, # BLOCK_16X16   -> BS_16x16
      11, # BLOCK_16X32   -> BS_16x32
      8,  # BLOCK_32X16   -> BS_32x16
      7,  # BLOCK_32X32   -> BS_32x32
      6,  # BLOCK_32X64   -> BS_32x64
      4,  # BLOCK_64X32   -> BS_64x32
      3,  # BLOCK_64X64   -> BS_64x64
      2,  # BLOCK_64X128  -> BS_64x128
      1,  # BLOCK_128X64  -> BS_128x64
      0,  # BLOCK_128X128 -> BS_128x128
      19, # BLOCK_4X16    -> BS_4x16
      14, # BLOCK_16X4    -> BS_16x4
      15, # BLOCK_8X32    -> BS_8x32
      9,  # BLOCK_32X8    -> BS_32x8
      10, # BLOCK_16X64   -> BS_16x64
      5,  # BLOCK_64X16   -> BS_64x16
    ]

    getter buf : Slice(UInt16)

    def initialize(q_idx : Int32)
      @buf = CdfTables.init_buffer(q_idx)
    end

    def initialize(@buf : Slice(UInt16))
    end

    def clone : CdfContext
      copy = Slice(UInt16).new(TOTAL_U16)
      copy.copy_from(@buf)
      CdfContext.new(copy)
    end

    def copy_from(other : CdfContext) : Nil
      @buf.copy_from(other.buf)
    end

    def reset_from_defaults!(q_idx : Int32) : Nil
      qcat = q_idx <= 20 ? 0 : (q_idx <= 60 ? 1 : (q_idx <= 120 ? 2 : 3))
      @buf[0, COEF_U16].copy_from(DEFAULT_COEF[qcat])
      @buf[REST_OFF, REST_U16].copy_from(DEFAULT_REST)
    end

    @[AlwaysInline]
    private def sl(off : Int32, len : Int32) : Slice(UInt16)
      @buf[off, len]
    end

    # --- Coefficient CDF accessors ---
    @[AlwaysInline]
    def eob_bin_16(ptype : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_16 + (ptype * 2 + ctx) * 8, 8)
    end

    @[AlwaysInline]
    def eob_bin_32(ptype : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_32 + (ptype * 2 + ctx) * 8, 8)
    end

    @[AlwaysInline]
    def eob_bin_64(ptype : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_64 + (ptype * 2 + ctx) * 8, 8)
    end

    @[AlwaysInline]
    def eob_bin_128(ptype : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_128 + (ptype * 2 + ctx) * 8, 8)
    end

    @[AlwaysInline]
    def eob_bin_256(ptype : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_256 + (ptype * 2 + ctx) * 16, 16)
    end

    @[AlwaysInline]
    def eob_bin_512(ptype : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_512 + ptype * 16, 16)
    end

    @[AlwaysInline]
    def eob_bin_1024(ptype : Int32) : Slice(UInt16)
      sl(OFF_EOB_BIN_1024 + ptype * 16, 16)
    end

    # eob_base_tok[txsz_ctx * 2 + ptype][ctx][4] (note: txsz_ctx == 4 has only ptype 0 -> idx 8)
    @[AlwaysInline]
    def eob_base_tok(txs_ctx : Int32, ptype : Int32, ctx : Int32) : Slice(UInt16)
      row = txs_ctx * 2 + ptype
      sl(OFF_EOB_BASE_TOK + (row * 4 + ctx) * 4, 4)
    end

    # base_tok_2d[txs_ctx * 2 + ptype][ctx][4] (ctx in 0..25)
    @[AlwaysInline]
    def base_tok_2d(txs_ctx : Int32, ptype : Int32, ctx : Int32) : Slice(UInt16)
      row = txs_ctx * 2 + ptype
      sl(OFF_BASE_TOK_2D + (row * 26 + ctx) * 4, 4)
    end

    # base_tok_1d[txs_ctx * 2 + ptype][ctx][4] (txs_ctx in 0..2, ctx in 0..14)
    @[AlwaysInline]
    def base_tok_1d(txs_ctx : Int32, ptype : Int32, ctx : Int32) : Slice(UInt16)
      row = txs_ctx * 2 + ptype
      sl(OFF_BASE_TOK_1D + (row * 15 + ctx) * 4, 4)
    end

    # br_tok[min(txs_ctx, 3)][ptype][ctx][4] (ctx in 0..20)
    @[AlwaysInline]
    def br_tok(txs_ctx : Int32, ptype : Int32, ctx : Int32) : Slice(UInt16)
      t = txs_ctx < 3 ? txs_ctx : 3
      sl(OFF_BR_TOK + ((t * 2 + ptype) * 21 + ctx) * 4, 4)
    end

    # eob_hi_bit[txs_ctx * 2 + ptype][eob_pt - 3][2]
    @[AlwaysInline]
    def eob_hi_bit(txs_ctx : Int32, ptype : Int32, ctx : Int32) : Slice(UInt16)
      row = txs_ctx * 2 + ptype
      sl(OFF_EOB_HI_BIT + (row * 9 + ctx) * 2, 2)
    end

    # coef.skip[txs_ctx][ctx][2] (all_zero / txb_skip)
    @[AlwaysInline]
    def coef_skip(txs_ctx : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_COEF_SKIP + (txs_ctx * 13 + ctx) * 2, 2)
    end

    # --- Mode CDF accessors ---
    @[AlwaysInline]
    def uv_mode(cfl_allowed : Int32, y_mode : Int32) : Slice(UInt16)
      sl(OFF_UV_MODE + (cfl_allowed * 13 + y_mode) * 16, 16)
    end

    # partition[bl][ctx][16] where bl = 0 (128x128), 1 (64x64), 2 (32x32), 3 (16x16), 4 (8x8)
    @[AlwaysInline]
    def partition(bl : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_PARTITION + (bl * 4 + ctx) * 16, 16)
    end

    @[AlwaysInline]
    def cfl_alpha(ctx : Int32) : Slice(UInt16)
      sl(OFF_CFL_ALPHA + ctx * 16, 16)
    end

    @[AlwaysInline]
    def txtp_inter1(txs_cat : Int32) : Slice(UInt16)
      sl(OFF_TXTP_INTER1 + txs_cat * 16, 16)
    end

    @[AlwaysInline]
    def txtp_inter2 : Slice(UInt16)
      sl(OFF_TXTP_INTER2, 16)
    end

    @[AlwaysInline]
    def txtp_intra1(txs_cat : Int32, intra_mode : Int32) : Slice(UInt16)
      sl(OFF_TXTP_INTRA1 + (txs_cat * 13 + intra_mode) * 8, 8)
    end

    @[AlwaysInline]
    def txtp_intra2(txs_cat : Int32, intra_mode : Int32) : Slice(UInt16)
      sl(OFF_TXTP_INTRA2 + (txs_cat * 13 + intra_mode) * 8, 8)
    end

    @[AlwaysInline]
    def cfl_sign : Slice(UInt16)
      sl(OFF_CFL_SIGN, 8)
    end

    @[AlwaysInline]
    def angle_delta(mode_minus_1 : Int32) : Slice(UInt16)
      sl(OFF_ANGLE_DELTA + mode_minus_1 * 8, 8)
    end

    @[AlwaysInline]
    def filter_intra : Slice(UInt16)
      sl(OFF_FILTER_INTRA, 8)
    end

    @[AlwaysInline]
    def seg_id(ctx : Int32) : Slice(UInt16)
      sl(OFF_SEG_ID + ctx * 8, 8)
    end

    @[AlwaysInline]
    def pal_sz(is_uv : Int32, bsize_ctx : Int32) : Slice(UInt16)
      sl(OFF_PAL_SZ + (is_uv * 7 + bsize_ctx) * 8, 8)
    end

    @[AlwaysInline]
    def color_map(is_uv : Int32, n_colors_minus_2 : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_COLOR_MAP + ((is_uv * 7 + n_colors_minus_2) * 5 + ctx) * 8, 8)
    end

    @[AlwaysInline]
    def txsz(tx_depth_ctx : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_TXSZ + (tx_depth_ctx * 3 + ctx) * 4, 4)
    end

    @[AlwaysInline]
    def delta_q : Slice(UInt16)
      sl(OFF_DELTA_Q, 4)
    end

    @[AlwaysInline]
    def delta_lf(idx : Int32) : Slice(UInt16)
      sl(OFF_DELTA_LF + idx * 4, 4)
    end

    @[AlwaysInline]
    def restore_switchable : Slice(UInt16)
      sl(OFF_RESTORE_SWITCHABLE, 4)
    end

    @[AlwaysInline]
    def restore_wiener : Slice(UInt16)
      sl(OFF_RESTORE_WIENER, 2)
    end

    @[AlwaysInline]
    def restore_sgrproj : Slice(UInt16)
      sl(OFF_RESTORE_SGRPROJ, 2)
    end

    @[AlwaysInline]
    def txtp_inter3(txs_cat : Int32) : Slice(UInt16)
      sl(OFF_TXTP_INTER3 + txs_cat * 2, 2)
    end

    @[AlwaysInline]
    def use_filter_intra(spec_bsize : Int32) : Slice(UInt16)
      idx = SPEC_BS_TO_DAV1D[spec_bsize] - 7 # BS_32x32 = 7
      sl(OFF_USE_FILTER_INTRA + idx * 2, 2)
    end

    @[AlwaysInline]
    def txpart(tx_size_ctx : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_TXPART + (tx_size_ctx * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def skip(ctx : Int32) : Slice(UInt16)
      sl(OFF_SKIP + ctx * 2, 2)
    end

    @[AlwaysInline]
    def pal_y(bsize_ctx : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_PAL_Y + (bsize_ctx * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def pal_uv(ctx : Int32) : Slice(UInt16)
      sl(OFF_PAL_UV + ctx * 2, 2)
    end

    @[AlwaysInline]
    def dc_sign(ptype : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_DC_SIGN + (ptype * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def intrabc : Slice(UInt16)
      sl(OFF_INTRABC, 2)
    end

    @[AlwaysInline]
    def y_mode(size_group : Int32) : Slice(UInt16)
      sl(OFF_Y_MODE + size_group * 16, 16)
    end

    @[AlwaysInline]
    def wedge_idx(bsize_ctx : Int32) : Slice(UInt16)
      sl(OFF_WEDGE_IDX + bsize_ctx * 16, 16)
    end

    @[AlwaysInline]
    def comp_inter_mode(ctx : Int32) : Slice(UInt16)
      sl(OFF_COMP_INTER_MODE + ctx * 8, 8)
    end

    @[AlwaysInline]
    def interp_filter(dir : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_FILTER + (dir * 8 + ctx) * 4, 4)
    end

    @[AlwaysInline]
    def interintra_mode(size_group : Int32) : Slice(UInt16)
      sl(OFF_INTERINTRA_MODE + size_group * 4, 4)
    end

    @[AlwaysInline]
    def motion_mode(spec_bsize : Int32) : Slice(UInt16)
      idx = SPEC_BS_TO_DAV1D[spec_bsize]
      sl(OFF_MOTION_MODE + idx * 4, 4)
    end

    @[AlwaysInline]
    def skip_mode(ctx : Int32) : Slice(UInt16)
      sl(OFF_SKIP_MODE + ctx * 2, 2)
    end

    @[AlwaysInline]
    def newmv_mode(ctx : Int32) : Slice(UInt16)
      sl(OFF_NEWMV_MODE + ctx * 2, 2)
    end

    @[AlwaysInline]
    def globalmv_mode(ctx : Int32) : Slice(UInt16)
      sl(OFF_GLOBALMV_MODE + ctx * 2, 2)
    end

    @[AlwaysInline]
    def refmv_mode(ctx : Int32) : Slice(UInt16)
      sl(OFF_REFMV_MODE + ctx * 2, 2)
    end

    @[AlwaysInline]
    def drl_bit(ctx : Int32) : Slice(UInt16)
      sl(OFF_DRL_BIT + ctx * 2, 2)
    end

    @[AlwaysInline]
    def is_inter(ctx : Int32) : Slice(UInt16)
      sl(OFF_INTRA + ctx * 2, 2)
    end

    @[AlwaysInline]
    def comp_mode(ctx : Int32) : Slice(UInt16)
      sl(OFF_COMP + ctx * 2, 2)
    end

    @[AlwaysInline]
    def comp_ref_type(ctx : Int32) : Slice(UInt16)
      sl(OFF_COMP_DIR + ctx * 2, 2)
    end

    @[AlwaysInline]
    def jnt_comp(ctx : Int32) : Slice(UInt16)
      sl(OFF_JNT_COMP + ctx * 2, 2)
    end

    @[AlwaysInline]
    def mask_comp(ctx : Int32) : Slice(UInt16)
      sl(OFF_MASK_COMP + ctx * 2, 2)
    end

    @[AlwaysInline]
    def wedge_comp(bsize_ctx : Int32) : Slice(UInt16)
      sl(OFF_WEDGE_COMP + bsize_ctx * 2, 2)
    end

    @[AlwaysInline]
    def single_ref(p : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_REF + (p * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def comp_fwd_ref(p : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_COMP_FWD_REF + (p * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def comp_bwd_ref(p : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_COMP_BWD_REF + (p * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def comp_uni_ref(p : Int32, ctx : Int32) : Slice(UInt16)
      sl(OFF_COMP_UNI_REF + (p * 3 + ctx) * 2, 2)
    end

    @[AlwaysInline]
    def seg_pred(ctx : Int32) : Slice(UInt16)
      sl(OFF_SEG_PRED + ctx * 2, 2)
    end

    @[AlwaysInline]
    def interintra(size_group : Int32) : Slice(UInt16)
      sl(OFF_INTERINTRA + size_group * 2, 2)
    end

    @[AlwaysInline]
    def interintra_wedge(bsize_ctx : Int32) : Slice(UInt16)
      sl(OFF_INTERINTRA_WEDGE + bsize_ctx * 2, 2)
    end

    @[AlwaysInline]
    def obmc(spec_bsize : Int32) : Slice(UInt16)
      idx = SPEC_BS_TO_DAV1D[spec_bsize]
      sl(OFF_OBMC + idx * 2, 2)
    end

    # --- MV & KF Y-Mode CDF accessors ---
    @[AlwaysInline]
    def mv_joint : Slice(UInt16)
      sl(OFF_MV_JOINT, 4)
    end

    @[AlwaysInline]
    def mv_classes(comp : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASSES, 16)
    end

    @[AlwaysInline]
    def mv_sign(comp : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_SIGN, 2)
    end

    @[AlwaysInline]
    def mv_class0(comp : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASS0, 2)
    end

    @[AlwaysInline]
    def mv_class0_fp(comp : Int32, d : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASS0_FP + d * 4, 4)
    end

    @[AlwaysInline]
    def mv_class0_hp(comp : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASS0_HP, 2)
    end

    @[AlwaysInline]
    def mv_classn(comp : Int32, bit : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASSN + bit * 2, 2)
    end

    @[AlwaysInline]
    def mv_classn_fp(comp : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASSN_FP, 4)
    end

    @[AlwaysInline]
    def mv_classn_hp(comp : Int32) : Slice(UInt16)
      sl(OFF_MV_COMP_0 + comp * OFF_MV_COMP_STRIDE + OFF_MV_CLASSN_HP, 2)
    end

    @[AlwaysInline]
    def kf_y_mode(above_ctx : Int32, left_ctx : Int32) : Slice(UInt16)
      sl(OFF_KFYM + (above_ctx * 5 + left_ctx) * 16, 16)
    end

    # Resets all adaptation counters (`cdf[n_symbols] = 0`) per AV1 Spec Section 7.21.
    def reset_counts! : Nil
      # Coef CDFs
      2.times do |p|
        2.times do |c|
          eob_bin_16(p, c)[4] = 0_u16
          eob_bin_32(p, c)[5] = 0_u16
          eob_bin_64(p, c)[6] = 0_u16
          eob_bin_128(p, c)[7] = 0_u16
          eob_bin_256(p, c)[8] = 0_u16
        end
        eob_bin_512(p)[9] = 0_u16
        eob_bin_1024(p)[10] = 0_u16
      end
      9.times do |row|
        4.times { |c| @buf[OFF_EOB_BASE_TOK + (row * 4 + c) * 4 + 2] = 0_u16 }
        26.times { |c| @buf[OFF_BASE_TOK_2D + (row * 26 + c) * 4 + 3] = 0_u16 }
        9.times { |c| @buf[OFF_EOB_HI_BIT + (row * 9 + c) * 2 + 1] = 0_u16 }
      end
      6.times do |row|
        15.times { |c| @buf[OFF_BASE_TOK_1D + (row * 15 + c) * 4 + 3] = 0_u16 }
      end
      4.times do |t|
        2.times do |p|
          21.times { |c| br_tok(t, p, c)[3] = 0_u16 }
        end
      end
      5.times do |t|
        13.times { |c| coef_skip(t, c)[1] = 0_u16 }
      end

      # Mode CDFs
      2.times do |cfl|
        13.times { |y| uv_mode(cfl, y)[cfl == 1 ? 13 : 12] = 0_u16 }
      end
      5.times do |bl|
        n_syms = bl == 4 ? 3 : (bl == 0 ? 7 : 9)
        4.times { |c| partition(bl, c)[n_syms] = 0_u16 }
      end
      6.times { |c| cfl_alpha(c)[15] = 0_u16 }
      2.times { |t| txtp_inter1(t)[15] = 0_u16 }
      txtp_inter2[11] = 0_u16
      2.times { |t| 13.times { |m| txtp_intra1(t, m)[6] = 0_u16 } }
      3.times { |t| 13.times { |m| txtp_intra2(t, m)[4] = 0_u16 } }
      cfl_sign[7] = 0_u16
      8.times { |m| angle_delta(m)[6] = 0_u16 }
      filter_intra[4] = 0_u16
      3.times { |c| seg_id(c)[7] = 0_u16 }
      2.times do |uv|
        7.times { |b| pal_sz(uv, b)[6] = 0_u16 }
        7.times do |n|
          5.times { |c| color_map(uv, n, c)[n + 1] = 0_u16 }
        end
      end
      4.times do |t|
        n_syms = t == 0 ? 1 : 2
        3.times { |c| txsz(t, c)[n_syms] = 0_u16 }
      end
      delta_q[3] = 0_u16
      5.times { |i| delta_lf(i)[3] = 0_u16 }
      restore_switchable[2] = 0_u16
      restore_wiener[1] = 0_u16
      restore_sgrproj[1] = 0_u16
      4.times { |t| txtp_inter3(t)[1] = 0_u16 }
      15.times { |i| @buf[OFF_USE_FILTER_INTRA + i * 2 + 1] = 0_u16 }
      7.times { |t| 3.times { |c| txpart(t, c)[1] = 0_u16 } }
      3.times { |c| skip(c)[1] = 0_u16 }
      7.times { |b| 3.times { |c| pal_y(b, c)[1] = 0_u16 } }
      2.times { |c| pal_uv(c)[1] = 0_u16 }
      2.times { |p| 3.times { |c| dc_sign(p, c)[1] = 0_u16 } }
      intrabc[1] = 0_u16
      4.times { |g| y_mode(g)[12] = 0_u16 }
      9.times { |b| wedge_idx(b)[15] = 0_u16 }
      8.times { |c| comp_inter_mode(c)[7] = 0_u16 }
      2.times { |d| 8.times { |c| interp_filter(d, c)[2] = 0_u16 } }
      3.times { |g| interintra_mode(g)[3] = 0_u16 }
      18.times { |i| @buf[OFF_MOTION_MODE + i * 4 + 2] = 0_u16 }
      3.times { |c| skip_mode(c)[1] = 0_u16 }
      6.times { |c| newmv_mode(c)[1] = 0_u16 }
      2.times { |c| globalmv_mode(c)[1] = 0_u16 }
      6.times { |c| refmv_mode(c)[1] = 0_u16 }
      3.times { |c| drl_bit(c)[1] = 0_u16 }
      4.times { |c| is_inter(c)[1] = 0_u16 }
      5.times { |c| comp_mode(c)[1] = 0_u16 }
      5.times { |c| comp_ref_type(c)[1] = 0_u16 }
      6.times { |c| jnt_comp(c)[1] = 0_u16 }
      6.times { |c| mask_comp(c)[1] = 0_u16 }
      9.times { |b| wedge_comp(b)[1] = 0_u16 }
      6.times { |p| 3.times { |c| single_ref(p, c)[1] = 0_u16 } }
      3.times { |p| 3.times { |c| comp_fwd_ref(p, c)[1] = 0_u16 } }
      2.times { |p| 3.times { |c| comp_bwd_ref(p, c)[1] = 0_u16 } }
      3.times { |p| 3.times { |c| comp_uni_ref(p, c)[1] = 0_u16 } }
      3.times { |c| seg_pred(c)[1] = 0_u16 }
      3.times { |g| interintra(g)[1] = 0_u16 }
      7.times { |b| interintra_wedge(b)[1] = 0_u16 }
      18.times { |i| @buf[OFF_OBMC + i * 2 + 1] = 0_u16 }

      # MV CDFs
      mv_joint[3] = 0_u16
      2.times do |comp|
        mv_classes(comp)[10] = 0_u16
        mv_sign(comp)[1] = 0_u16
        mv_class0(comp)[1] = 0_u16
        2.times { |d| mv_class0_fp(comp, d)[3] = 0_u16 }
        mv_class0_hp(comp)[1] = 0_u16
        10.times { |b| mv_classn(comp, b)[1] = 0_u16 }
        mv_classn_fp(comp)[3] = 0_u16
        mv_classn_hp(comp)[1] = 0_u16
      end

      # KF Y-mode CDFs
      5.times do |a|
        5.times { |l| kf_y_mode(a, l)[12] = 0_u16 }
      end
    end
  end
end
