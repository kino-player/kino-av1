module Kino::AV1
  # Inter-frame block decoding extensions for `TileDecoder`.
  class TileDecoder
    # AV1 Spec Section 8.3.2: get_is_inter_ctx (0..3)
    private def get_is_inter_ctx(tr : Int32, tc : Int32, avail_u : Bool, avail_l : Bool) : Int32
      if avail_u && avail_l
        a = @above_intra[tc] != 0_u8
        l = @left_intra[tr] != 0_u8
        (a && l) ? 3 : ((a || l) ? 1 : 0)
      elsif avail_u
        @above_intra[tc] != 0_u8 ? 2 : 0
      elsif avail_l
        @left_intra[tr] != 0_u8 ? 2 : 0
      else
        0
      end
    end

    # AV1 Spec Section 8.3.2: comp_mode context (0..4)
    private def get_comp_mode_ctx(tr : Int32, tc : Int32, avail_u : Bool, avail_l : Bool) : Int32
      if avail_u && avail_l
        ac = @above_comp[tc] != 0_u8
        lc = @left_comp[tr] != 0_u8
        if ac && lc
          4
        elsif ac
          lr = @left_ref0[tr].to_i32
          2 + ((lr < 0 || lr >= BWDREF_FRAME) ? 1 : 0)
        elsif lc
          ar = @above_ref0[tc].to_i32
          2 + ((ar < 0 || ar >= BWDREF_FRAME) ? 1 : 0)
        else
          ar_bwd = @above_ref0[tc].to_i32 >= BWDREF_FRAME
          lr_bwd = @left_ref0[tr].to_i32 >= BWDREF_FRAME
          (ar_bwd ^ lr_bwd) ? 1 : 0
        end
      elsif avail_u
        @above_comp[tc] != 0_u8 ? 3 : (@above_ref0[tc].to_i32 >= BWDREF_FRAME ? 1 : 0)
      elsif avail_l
        @left_comp[tr] != 0_u8 ? 3 : (@left_ref0[tr].to_i32 >= BWDREF_FRAME ? 1 : 0)
      else
        1
      end
    end

    # AV1 Spec Section 8.3.2 / dav1d get_comp_dir_ctx (0..4)
    private def get_comp_ref_type_ctx(tr : Int32, tc : Int32, avail_u : Bool, avail_l : Bool) : Int32
      a_intra = !avail_u || @above_intra[tc] != 0_u8
      l_intra = !avail_l || @left_intra[tr] != 0_u8
      a_comp = !a_intra && @above_comp[tc] != 0_u8
      l_comp = !l_intra && @left_comp[tr] != 0_u8
      a_ref0 = avail_u ? @above_ref0[tc].to_i32 : -1
      l_ref0 = avail_l ? @left_ref0[tr].to_i32 : -1
      a_uni = a_comp && ((a_ref0 >= BWDREF_FRAME) == (@above_ref1[tc].to_i32 >= BWDREF_FRAME))
      l_uni = l_comp && ((l_ref0 >= BWDREF_FRAME) == (@left_ref1[tr].to_i32 >= BWDREF_FRAME))

      if avail_u && avail_l
        return 2 if a_intra && l_intra
        if a_intra || l_intra
          comp = a_intra ? l_comp : a_comp
          uni = a_intra ? l_uni : a_uni
          return 2 unless comp
          return 1 + (uni ? 2 : 0)
        end
        if !a_comp && !l_comp
          1 + (((a_ref0 >= BWDREF_FRAME) == (l_ref0 >= BWDREF_FRAME)) ? 2 : 0)
        elsif !a_comp || !l_comp
          uni = a_comp ? a_uni : l_uni
          return 1 unless uni
          3 + (((a_ref0 >= BWDREF_FRAME) == (l_ref0 >= BWDREF_FRAME)) ? 1 : 0)
        else
          return 0 if !a_uni && !l_uni
          return 2 if !a_uni || !l_uni
          3 + (((a_ref0 == BWDREF_FRAME) == (l_ref0 == BWDREF_FRAME)) ? 1 : 0)
        end
      elsif avail_u || avail_l
        intra = avail_l ? l_intra : a_intra
        comp = avail_l ? l_comp : a_comp
        uni = avail_l ? l_uni : a_uni
        return 2 if intra || !comp
        uni ? 4 : 0
      else
        2
      end
    end

    # Counts how many neighbor refs fall in `[lo, hi]` across above and left.
    private def count_neighbor_refs(tr : Int32, tc : Int32, avail_u : Bool, avail_l : Bool, lo : Int32, hi : Int32) : Int32
      cnt = 0
      if avail_u && @above_intra[tc] == 0_u8
        r0 = @above_ref0[tc].to_i32
        r1 = @above_ref1[tc].to_i32
        cnt += 1 if r0 >= lo && r0 <= hi
        cnt += 1 if r1 >= lo && r1 <= hi
      end
      if avail_l && @left_intra[tr] == 0_u8
        r0 = @left_ref0[tr].to_i32
        r1 = @left_ref1[tr].to_i32
        cnt += 1 if r0 >= lo && r0 <= hi
        cnt += 1 if r1 >= lo && r1 <= hi
      end
      cnt
    end

    @[AlwaysInline]
    private def ref_count_ctx(c0 : Int32, c1 : Int32) : Int32
      c0 < c1 ? 0 : (c0 == c1 ? 1 : 2)
    end

    # Reads single or compound reference frames (AV1 Spec Section 5.11.25).
    # Returns `{ref0, ref1, is_compound}`.
    private def read_ref_frames(tr : Int32, tc : Int32, bsize : Int32, avail_u : Bool, avail_l : Bool, seg_id : Int32) : {Int32, Int32, Bool}
      if @fh.segmentation_enabled && @fh.feature_enabled[seg_id][SEG_LVL_REF_FRAME]
        return {@fh.feature_data[seg_id][SEG_LVL_REF_FRAME], NONE_FRAME, false}
      end
      if @fh.segmentation_enabled && @fh.feature_enabled[seg_id][SEG_LVL_GLOBALMV]
        return {LAST_FRAME, NONE_FRAME, false}
      end

      is_comp = false
      if @fh.reference_select && Math.min(1 << MI_WIDTH_LOG2[bsize], 1 << MI_HEIGHT_LOG2[bsize]) >= 2
        ctx = get_comp_mode_ctx(tr, tc, avail_u, avail_l)
        is_comp = @ec.read_bool_adapt(@cdf.comp_mode(ctx)) != 0
      end

      if is_comp
        dir_ctx = get_comp_ref_type_ctx(tr, tc, avail_u, avail_l)
        comp_ref_type = @ec.read_bool_adapt(@cdf.comp_ref_type(dir_ctx))
        if comp_ref_type == 0
          # Unidirectional compound
          fwd_cnt = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST_FRAME, GOLDEN_FRAME)
          bwd_cnt = count_neighbor_refs(tr, tc, avail_u, avail_l, BWDREF_FRAME, ALTREF_FRAME)
          p0 = @ec.read_bool_adapt(@cdf.comp_uni_ref(0, ref_count_ctx(fwd_cnt, bwd_cnt)))
          if p0 != 0
            return {BWDREF_FRAME, ALTREF_FRAME, true}
          else
            c_l2 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST2_FRAME, LAST2_FRAME)
            c_l3g = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST3_FRAME, GOLDEN_FRAME)
            p1 = @ec.read_bool_adapt(@cdf.comp_uni_ref(1, ref_count_ctx(c_l2, c_l3g)))
            if p1 == 0
              return {LAST_FRAME, LAST2_FRAME, true}
            else
              c_l3 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST3_FRAME, LAST3_FRAME)
              c_g = count_neighbor_refs(tr, tc, avail_u, avail_l, GOLDEN_FRAME, GOLDEN_FRAME)
              p2 = @ec.read_bool_adapt(@cdf.comp_uni_ref(2, ref_count_ctx(c_l3, c_g)))
              return {LAST_FRAME, p2 == 0 ? LAST3_FRAME : GOLDEN_FRAME, true}
            end
          end
        else
          # Bidirectional compound
          c_l12 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST_FRAME, LAST2_FRAME)
          c_l3g = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST3_FRAME, GOLDEN_FRAME)
          fp0 = @ec.read_bool_adapt(@cdf.comp_fwd_ref(0, ref_count_ctx(c_l12, c_l3g)))
          ref0 = if fp0 == 0
                   c_l1 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST_FRAME, LAST_FRAME)
                   c_l2 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST2_FRAME, LAST2_FRAME)
                   @ec.read_bool_adapt(@cdf.comp_fwd_ref(1, ref_count_ctx(c_l1, c_l2))) == 0 ? LAST_FRAME : LAST2_FRAME
                 else
                   c_l3 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST3_FRAME, LAST3_FRAME)
                   c_g = count_neighbor_refs(tr, tc, avail_u, avail_l, GOLDEN_FRAME, GOLDEN_FRAME)
                   @ec.read_bool_adapt(@cdf.comp_fwd_ref(2, ref_count_ctx(c_l3, c_g))) == 0 ? LAST3_FRAME : GOLDEN_FRAME
                 end

          c_b2 = count_neighbor_refs(tr, tc, avail_u, avail_l, BWDREF_FRAME, ALTREF2_FRAME)
          c_ar = count_neighbor_refs(tr, tc, avail_u, avail_l, ALTREF_FRAME, ALTREF_FRAME)
          bp0 = @ec.read_bool_adapt(@cdf.comp_bwd_ref(0, ref_count_ctx(c_b2, c_ar)))
          ref1 = if bp0 != 0
                   ALTREF_FRAME
                 else
                   c_b = count_neighbor_refs(tr, tc, avail_u, avail_l, BWDREF_FRAME, BWDREF_FRAME)
                   c_a2 = count_neighbor_refs(tr, tc, avail_u, avail_l, ALTREF2_FRAME, ALTREF2_FRAME)
                   @ec.read_bool_adapt(@cdf.comp_bwd_ref(1, ref_count_ctx(c_b, c_a2))) == 0 ? BWDREF_FRAME : ALTREF2_FRAME
                 end
          return {ref0, ref1, true}
        end
      else
        # Single reference
        fwd_cnt = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST_FRAME, GOLDEN_FRAME)
        bwd_cnt = count_neighbor_refs(tr, tc, avail_u, avail_l, BWDREF_FRAME, ALTREF_FRAME)
        p1 = @ec.read_bool_adapt(@cdf.single_ref(0, ref_count_ctx(fwd_cnt, bwd_cnt)))
        if p1 != 0
          c_b2 = count_neighbor_refs(tr, tc, avail_u, avail_l, BWDREF_FRAME, ALTREF2_FRAME)
          c_ar = count_neighbor_refs(tr, tc, avail_u, avail_l, ALTREF_FRAME, ALTREF_FRAME)
          p2 = @ec.read_bool_adapt(@cdf.single_ref(1, ref_count_ctx(c_b2, c_ar)))
          if p2 != 0
            return {ALTREF_FRAME, NONE_FRAME, false}
          else
            c_b = count_neighbor_refs(tr, tc, avail_u, avail_l, BWDREF_FRAME, BWDREF_FRAME)
            c_a2 = count_neighbor_refs(tr, tc, avail_u, avail_l, ALTREF2_FRAME, ALTREF2_FRAME)
            p6 = @ec.read_bool_adapt(@cdf.single_ref(5, ref_count_ctx(c_b, c_a2)))
            return {p6 == 0 ? BWDREF_FRAME : ALTREF2_FRAME, NONE_FRAME, false}
          end
        else
          c_l12 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST_FRAME, LAST2_FRAME)
          c_l3g = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST3_FRAME, GOLDEN_FRAME)
          p3 = @ec.read_bool_adapt(@cdf.single_ref(2, ref_count_ctx(c_l12, c_l3g)))
          if p3 == 0
            c_l1 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST_FRAME, LAST_FRAME)
            c_l2 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST2_FRAME, LAST2_FRAME)
            p4 = @ec.read_bool_adapt(@cdf.single_ref(3, ref_count_ctx(c_l1, c_l2)))
            return {p4 == 0 ? LAST_FRAME : LAST2_FRAME, NONE_FRAME, false}
          else
            c_l3 = count_neighbor_refs(tr, tc, avail_u, avail_l, LAST3_FRAME, LAST3_FRAME)
            c_g = count_neighbor_refs(tr, tc, avail_u, avail_l, GOLDEN_FRAME, GOLDEN_FRAME)
            p5 = @ec.read_bool_adapt(@cdf.single_ref(4, ref_count_ctx(c_l3, c_g)))
            return {p5 == 0 ? LAST3_FRAME : GOLDEN_FRAME, NONE_FRAME, false}
          end
        end
      end
    end

    # AV1 Spec Section 5.11.29: lower_mv_precision()
    @[AlwaysInline]
    private def fix_mv_precision(v : Int32) : Int32
      if @fh.force_integer_mv
        (v - (v >> 31) + 3) & ~7
      elsif !@fh.allow_high_precision_mv
        (v - (v >> 31)) & ~1
      else
        v
      end
    end

    # AV1 Spec Section 5.11.30: read_mv() -> {d_row, d_col}
    private def read_mv_diff : {Int32, Int32}
      joint = @ec.read_symbol(@cdf.mv_joint, 3)
      dr = (joint == 2 || joint == 3) ? read_mv_component(0) : 0
      dc = (joint == 1 || joint == 3) ? read_mv_component(1) : 0
      {dr, dc}
    end

    # AV1 Spec Section 5.11.31: read_mv_component(comp)
    private def read_mv_component(comp : Int32) : Int32
      sign = @ec.read_bool_adapt(@cdf.mv_sign(comp))
      mv_class = @ec.read_symbol(@cdf.mv_classes(comp), 10)
      if mv_class == 0
        d = @ec.read_bool_adapt(@cdf.mv_class0(comp))
        fr = @fh.force_integer_mv ? 3 : @ec.read_symbol(@cdf.mv_class0_fp(comp, d), 3)
        hp = (!@fh.force_integer_mv && @fh.allow_high_precision_mv) ? @ec.read_bool_adapt(@cdf.mv_class0_hp(comp)) : 1
        mag = ((d << 3) | (fr << 1) | hp) + 1
      else
        d = 0
        mv_class.times do |i|
          d |= @ec.read_bool_adapt(@cdf.mv_classn(comp, i)) << i
        end
        fr = @fh.force_integer_mv ? 3 : @ec.read_symbol(@cdf.mv_classn_fp(comp), 3)
        hp = (!@fh.force_integer_mv && @fh.allow_high_precision_mv) ? @ec.read_bool_adapt(@cdf.mv_classn_hp(comp)) : 1
        mag = ((2 << (mv_class + 2)) | (d << 3) | (fr << 1) | hp) + 1
      end
      sign != 0 ? -mag : mag
    end

    @[AlwaysInline]
    private def get_drl_ctx(stack : StaticArray(CandidateMV, 8), idx : Int32) : Int32
      w0 = stack[idx].weight
      w1 = stack[idx + 1].weight
      if w0 >= 640 && w1 >= 640
        0
      elsif w0 >= 640 && w1 < 640
        1
      else
        2
      end
    end

    @[AlwaysInline]
    private def get_comp_inter_mode_ctx(refmv_ctx : Int32, newmv_ctx : Int32) : Int32
      case refmv_ctx >> 1
      when 0 then Math.min(newmv_ctx, 1)
      when 1 then 1 + Math.min(newmv_ctx, 3)
      else        Constants.clamp(3 + newmv_ctx, 4, 7)
      end
    end

    private def get_filter_ctx(tr : Int32, tc : Int32, avail_u : Bool, avail_l : Bool, is_comp : Bool, dir : Int32, ref0 : Int32) : Int32
      af = (avail_u && (@above_ref0[tc].to_i32 == ref0 || @above_ref1[tc].to_i32 == ref0)) ? @above_filter[dir][tc].to_i32 : 3
      lf = (avail_l && (@left_ref0[tr].to_i32 == ref0 || @left_ref1[tr].to_i32 == ref0)) ? @left_filter[dir][tr].to_i32 : 3
      base = is_comp ? 4 : 0
      if af == lf
        base + af
      elsif af == 3
        base + lf
      elsif lf == 3
        base + af
      else
        base + 3
      end
    end

    # Wedge context index for interintra (0..6 for 8x8..32x32, -1 if not allowed)
    INTERINTRA_WEDGE_CTX = StaticArray[
      -1, -1, -1, 0, 1, 2, 3, 4, 5, 6, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1,
    ]

    # Checks if any causal above/left/top-right neighbor has matching reference frame `ref0` (for local warp eligibility).
    private def has_matching_ref_neighbor?(r : Int32, c : Int32, bw_mi : Int32, bh_mi : Int32, ref0 : Int32, avail_u : Bool, avail_l : Bool) : Bool
      if avail_u
        c_end = Math.min(c + bw_mi, @mi_col_end)
        cc = c
        while cc < c_end
          idx = (r - 1) * @fb.mi_cols + cc
          return true if @fb.mi_is_inter[idx] != 0_u8 && @fb.mi_ref0[idx].to_i32 == ref0 && @fb.mi_ref1[idx].to_i32 == NONE_FRAME
          cc += 1
        end
        # Top-right
        if c + bw_mi < @mi_col_end && has_top_right_for_block(r, c, BLOCK_8X8, 0)
          idx = (r - 1) * @fb.mi_cols + (c + bw_mi)
          return true if @fb.mi_is_inter[idx] != 0_u8 && @fb.mi_ref0[idx].to_i32 == ref0 && @fb.mi_ref1[idx].to_i32 == NONE_FRAME
        end
      end
      if avail_l
        r_end = Math.min(r + bh_mi, @mi_row_end)
        rr = r
        while rr < r_end
          idx = rr * @fb.mi_cols + (c - 1)
          return true if @fb.mi_is_inter[idx] != 0_u8 && @fb.mi_ref0[idx].to_i32 == ref0 && @fb.mi_ref1[idx].to_i32 == NONE_FRAME
          rr += 1
        end
        # Top-left
        if avail_u
          idx = (r - 1) * @fb.mi_cols + (c - 1)
          return true if @fb.mi_is_inter[idx] != 0_u8 && @fb.mi_ref0[idx].to_i32 == ref0 && @fb.mi_ref1[idx].to_i32 == NONE_FRAME
        end
      end
      false
    end

    # Checks if any causal above/left neighbor (at odd MI indices) is an inter block (AV1 Spec Section 5.11.27).
    private def has_overlappable_candidates?(r : Int32, c : Int32, bw_mi : Int32, bh_mi : Int32, avail_u : Bool, avail_l : Bool) : Bool
      if avail_u
        c_end = Math.min(c + bw_mi, @mi_col_end)
        cc = c + 1
        while cc < c_end
          return true if @fb.mi_is_inter[(r - 1) * @fb.mi_cols + cc] != 0_u8
          cc += 2
        end
      end
      if avail_l
        r_end = Math.min(r + bh_mi, @mi_row_end)
        rr = r + 1
        while rr < r_end
          return true if @fb.mi_is_inter[rr * @fb.mi_cols + (c - 1)] != 0_u8
          rr += 2
        end
      end
      false
    end

    # Complete Inter block decoding (AV1 Spec Section 5.11.25 - 5.11.38).
    private def decode_inter_block(
      r : Int32,
      c : Int32,
      tr : Int32,
      tc : Int32,
      bsize : Int32,
      bw_mi : Int32,
      bh_mi : Int32,
      avail_u : Bool,
      avail_l : Bool,
      seg_id : Int32,
      skip : Bool,
      skip_mode : Bool,
    ) : Nil
      # 1. Reference frames
      if skip_mode
        ref0 = @fh.skip_mode_frame[0]
        ref1 = @fh.skip_mode_frame[1]
        is_comp = true
      else
        ref0, ref1, is_comp = read_ref_frames(tr, tc, bsize, avail_u, avail_l, seg_id)
      end

      # 2. Build MV reference stack
      mv_res = MvRefs.find_mv_stack(
        @fb, @fh, @mf, r, c, bsize, ref0, ref1,
        @mi_row_start, @mi_row_end, @mi_col_start, @mi_col_end, is_comp,
      )

      # 3. Inter mode
      y_mode = if skip_mode
                 NEAREST_NEARESTMV
               elsif @fh.segmentation_enabled && @fh.feature_enabled[seg_id][SEG_LVL_GLOBALMV]
                 GLOBALMV
               elsif is_comp
                 ctx = get_comp_inter_mode_ctx(mv_res.refmv_ctx, mv_res.newmv_ctx)
                 @ec.read_symbol(@cdf.comp_inter_mode(ctx), 7) + NEAREST_NEARESTMV
               else
                 if @ec.read_bool_adapt(@cdf.newmv_mode(mv_res.newmv_ctx)) == 0
                   NEWMV
                 elsif @ec.read_bool_adapt(@cdf.globalmv_mode(mv_res.zeromv_ctx)) == 0
                   GLOBALMV
                 elsif @ec.read_bool_adapt(@cdf.refmv_mode(mv_res.refmv_ctx)) == 0
                   NEARESTMV
                 else
                   NEARMV
                 end
               end

      # 4. DRL index
      drl_idx = 0
      unless skip_mode
        if y_mode == NEWMV || y_mode == NEW_NEWMV
          2.times do |idx|
            break unless mv_res.count > idx + 1
            dctx = get_drl_ctx(mv_res.stack, idx)
            break if @ec.read_bool_adapt(@cdf.drl_bit(dctx)) == 0
            drl_idx = idx + 1
          end
        elsif y_mode == NEARMV || y_mode == NEAR_NEARMV || y_mode == NEAR_NEWMV || y_mode == NEW_NEARMV
          2.times do |idx|
            break unless mv_res.count > idx + 2
            dctx = get_drl_ctx(mv_res.stack, idx + 1)
            break if @ec.read_bool_adapt(@cdf.drl_bit(dctx)) == 0
            drl_idx = idx + 1
          end
        end
      end

      # 5. Assign MVs (applying lower_mv_precision when force_integer_mv or !allow_high_precision_mv)
      mv0_r = 0; mv0_c = 0
      mv1_r = 0; mv1_c = 0
      case y_mode
      when NEARESTMV
        mv0_r = fix_mv_precision(mv_res.stack[0].row0)
        mv0_c = fix_mv_precision(mv_res.stack[0].col0)
      when NEARMV
        mv0_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row0)
        mv0_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col0)
      when GLOBALMV
        mv0_r = mv_res.global_row0; mv0_c = mv_res.global_col0
      when NEWMV
        dr, dc = read_mv_diff
        mv0_r = fix_mv_precision(mv_res.stack[drl_idx].row0) + dr
        mv0_c = fix_mv_precision(mv_res.stack[drl_idx].col0) + dc
      when NEAREST_NEARESTMV
        mv0_r = fix_mv_precision(mv_res.stack[0].row0)
        mv0_c = fix_mv_precision(mv_res.stack[0].col0)
        mv1_r = fix_mv_precision(mv_res.stack[0].row1)
        mv1_c = fix_mv_precision(mv_res.stack[0].col1)
      when NEAR_NEARMV
        mv0_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row0)
        mv0_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col0)
        mv1_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row1)
        mv1_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col1)
      when GLOBAL_GLOBALMV
        mv0_r = mv_res.global_row0; mv0_c = mv_res.global_col0
        mv1_r = mv_res.global_row1; mv1_c = mv_res.global_col1
      when NEAREST_NEWMV
        mv0_r = fix_mv_precision(mv_res.stack[0].row0)
        mv0_c = fix_mv_precision(mv_res.stack[0].col0)
        dr, dc = read_mv_diff
        mv1_r = fix_mv_precision(mv_res.stack[0].row1) + dr
        mv1_c = fix_mv_precision(mv_res.stack[0].col1) + dc
      when NEW_NEARESTMV
        dr, dc = read_mv_diff
        mv0_r = fix_mv_precision(mv_res.stack[0].row0) + dr
        mv0_c = fix_mv_precision(mv_res.stack[0].col0) + dc
        mv1_r = fix_mv_precision(mv_res.stack[0].row1)
        mv1_c = fix_mv_precision(mv_res.stack[0].col1)
      when NEAR_NEWMV
        mv0_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row0)
        mv0_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col0)
        dr, dc = read_mv_diff
        mv1_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row1) + dr
        mv1_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col1) + dc
      when NEW_NEARMV
        dr, dc = read_mv_diff
        mv0_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row0) + dr
        mv0_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col0) + dc
        mv1_r = fix_mv_precision(mv_res.stack[drl_idx + 1].row1)
        mv1_c = fix_mv_precision(mv_res.stack[drl_idx + 1].col1)
      when NEW_NEWMV
        dr0, dc0 = read_mv_diff
        dr1, dc1 = read_mv_diff
        mv0_r = fix_mv_precision(mv_res.stack[drl_idx].row0) + dr0
        mv0_c = fix_mv_precision(mv_res.stack[drl_idx].col0) + dc0
        mv1_r = fix_mv_precision(mv_res.stack[drl_idx].row1) + dr1
        mv1_c = fix_mv_precision(mv_res.stack[drl_idx].col1) + dc1
      end

      # 5b. Interintra compound flags (when seq.enable_interintra_compound? && !is_comp && !skip_mode)
      is_interintra = false
      interintra_mode = 0
      wedge_interintra = false
      wedge_idx = 0
      if !skip_mode && !is_comp && @seq.enable_interintra_compound?
        wctx = INTERINTRA_WEDGE_CTX[bsize]
        if wctx >= 0
          ii_grp = BLOCK_SIZE_GROUP[bsize] - 1
          if @ec.read_bool_adapt(@cdf.interintra(ii_grp)) != 0
            is_interintra = true
            interintra_mode = @ec.read_symbol(@cdf.interintra_mode(ii_grp), 3)
            wedge_interintra = @ec.read_bool_adapt(@cdf.interintra_wedge(wctx)) != 0
            if wedge_interintra
              wedge_idx = @ec.read_symbol(@cdf.wedge_idx(wctx), 15)
            end
          end
        end
      end

      # 6. Motion mode (SIMPLE vs OBMC vs LOCALWARP)
      motion_mode = SIMPLE_TRANSLATION
      if !skip_mode && !is_interintra && @fh.is_motion_mode_switchable && !is_comp && Math.min(bw_mi, bh_mi) >= 2 &&
         !(!@fh.force_integer_mv && y_mode == GLOBALMV && @fh.gm_type[ref0] >= GM_ROTZOOM) &&
         has_overlappable_candidates?(r, c, bw_mi, bh_mi, avail_u, avail_l)
        allow_warp = @fh.allow_warped_motion && !@fh.force_integer_mv && has_matching_ref_neighbor?(r, c, bw_mi, bh_mi, ref0, avail_u, avail_l)
        if allow_warp
          motion_mode = @ec.read_symbol(@cdf.motion_mode(bsize), 2)
        else
          motion_mode = @ec.read_bool_adapt(@cdf.obmc(bsize))
        end
      end

      # 7. Interpolation filter (AV1 Spec Section 5.11.27: skip for GLOBALMV w/ non-translation & GLOBAL_GLOBALMV when min(w,h)>=8)
      has_subpel_filter = if skip_mode || motion_mode == LOCALWARP
                            false
                          elsif y_mode == GLOBALMV
                            Math.min(bw_mi, bh_mi) == 1 || @fh.gm_type[ref0] == GM_TRANSLATION
                          elsif y_mode == GLOBAL_GLOBALMV
                            Math.min(bw_mi, bh_mi) == 1 || @fh.gm_type[ref0] == GM_TRANSLATION || @fh.gm_type[ref1] == GM_TRANSLATION
                          else
                            true
                          end
      filter_v = @fh.interpolation_filter == SWITCHABLE ? EIGHTTAP_REGULAR : @fh.interpolation_filter
      filter_h = filter_v
      if has_subpel_filter && @fh.interpolation_filter == SWITCHABLE
        ctx_v = get_filter_ctx(tr, tc, avail_u, avail_l, is_comp, 0, ref0)
        filter_v = @ec.read_symbol(@cdf.interp_filter(0, ctx_v), 2)
        if @seq.enable_dual_filter?
          ctx_h = get_filter_ctx(tr, tc, avail_u, avail_l, is_comp, 1, ref0)
          filter_h = @ec.read_symbol(@cdf.interp_filter(1, ctx_h), 2)
        else
          filter_h = filter_v
        end
      end

      # 8. Inter Prediction for Y, U, V
      has_chroma = ((r + bh_mi) & 1) == 0 && ((c + bw_mi) & 1) == 0
      uv_bsize = Constants.subsampled_bsize(bsize, 1, 1)
      ref_fb0 = @ref_frames[@fh.ref_frame_idx[ref0 - LAST_FRAME]].not_nil!
      ref_fb1 = is_comp ? @ref_frames[@fh.ref_frame_idx[ref1 - LAST_FRAME]].not_nil! : ref_fb0

      predict_inter_plane(0, r, c, bsize, ref_fb0, ref_fb1, is_comp, mv0_r, mv0_c, mv1_r, mv1_c, filter_h, filter_v)
      if motion_mode == OBMC_CAUSAL
        apply_obmc_plane(0, r, c, bsize, avail_u, avail_l)
      end

      if has_chroma
        cr = r & ~1
        cc = c & ~1
        predict_inter_plane(1, cr, cc, uv_bsize, ref_fb0, ref_fb1, is_comp, mv0_r, mv0_c, mv1_r, mv1_c, filter_h, filter_v)
        predict_inter_plane(2, cr, cc, uv_bsize, ref_fb0, ref_fb1, is_comp, mv0_r, mv0_c, mv1_r, mv1_c, filter_h, filter_v)
        if motion_mode == OBMC_CAUSAL
          apply_obmc_plane(1, cr, cc, uv_bsize, avail_u, avail_l)
          apply_obmc_plane(2, cr, cc, uv_bsize, avail_u, avail_l)
        end
      end

      # 9. Transform tree & residual reconstruction
      lossless = @fh.lossless_array[seg_id]
      max_tx = lossless ? TX_4X4 : MAX_TX_SIZE_RECT[bsize]
      uv_tx_size = lossless ? TX_4X4 : MAX_TX_SIZE_RECT[uv_bsize]
      q_idx = @fh.get_qindex(false, seg_id, @current_q_index)
      dc_q_y = DC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_y_dc, 0, 255)]
      ac_q_y = AC_QLOOKUP_8[Constants.clamp(q_idx, 0, 255)]
      dc_q_u = DC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_u_dc, 0, 255)]
      ac_q_u = AC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_u_ac, 0, 255)]
      dc_q_v = DC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_v_dc, 0, 255)]
      ac_q_v = AC_QLOOKUP_8[Constants.clamp(q_idx + @fh.delta_q_v_ac, 0, 255)]

      # Read variable TX split tree (for luma) when !skip && tx_mode == TX_MODE_SELECT
      tx_w_mi = TX_WIDTH[max_tx] >> 2
      tx_h_mi = TX_HEIGHT[max_tx] >> 2

      if skip
        clear_level_ctxs(0, tr, tc, bw_mi, bh_mi)
        if has_chroma
          ctr = ((r & ~1) - @mi_row_start) >> 1
          ctc = ((c & ~1) - @mi_col_start) >> 1
          clear_level_ctxs(1, ctr, ctc, Math.max(1, bw_mi >> 1), Math.max(1, bh_mi >> 1))
          clear_level_ctxs(2, ctr, ctc, Math.max(1, bw_mi >> 1), Math.max(1, bh_mi >> 1))
        end
        # Fill MI tx_size with max_tx
        fill_mi_tx_size(r, c, bw_mi, bh_mi, max_tx)
      else
        # Step 1: Read entire var-tx split tree FIRST (AV1 Spec Section 5.11.45),
        # collecting leaf transform blocks, THEN decode coefficients for all leaves!
        tx_leaves = Array({Int32, Int32, Int32, Int32, Int32}).new(16)
        if @fh.tx_mode == TX_MODE_SELECT && !lossless && TX_SIZE_SQR_UP[max_tx] > TX_4X4
          by_mi = 0
          while by_mi < bh_mi && (r + by_mi) < @fh.mi_rows
            bx_mi = 0
            while bx_mi < bw_mi && (c + bx_mi) < @fh.mi_cols
              read_inter_vartx_tree(r + by_mi, c + bx_mi, tr + by_mi, tc + bx_mi, max_tx, 0, tx_leaves)
              bx_mi += tx_w_mi
            end
            by_mi += tx_h_mi
          end
        else
          by_mi = 0
          while by_mi < bh_mi && (r + by_mi) < @fh.mi_rows
            bx_mi = 0
            while bx_mi < bw_mi && (c + bx_mi) < @fh.mi_cols
              tx_leaves << {r + by_mi, c + bx_mi, tr + by_mi, tc + bx_mi, max_tx}
              fill_mi_tx_size(r + by_mi, c + bx_mi, tx_w_mi, tx_h_mi, max_tx)
              bx_mi += tx_w_mi
            end
            by_mi += tx_h_mi
          end
          lw = (TX_WIDTH_LOG2[max_tx] - 2).to_u8
          lh = (TX_HEIGHT_LOG2[max_tx] - 2).to_u8
          w_e = Math.min(tc + bw_mi, @above_vartx.size)
          h_e = Math.min(tr + bh_mi, @left_vartx.size)
          (tc...w_e).each { |i| @above_vartx[i] = lw }
          (tr...h_e).each { |i| @left_vartx[i] = lh }
        end

        # Step 2: Decode luma transform block coefficients (recording top-left collocated luma tx_type for chroma)
        luma_tx_types = StaticArray(Int32, 64).new(DCT_DCT)
        tx_leaves.each do |lr, lc, ltr, ltc, ltx|
          lt = decode_inter_tx_block(0, lr, lc, ltr, ltc, ltx, bsize, lossless, q_idx, dc_q_y, ac_q_y)
          ly_end = Math.min(lr - r + (TX_HEIGHT[ltx] >> 2), bh_mi)
          lx_end = Math.min(lc - c + (TX_WIDTH[ltx] >> 2), bw_mi)
          ((lr - r)...ly_end).each do |dy|
            next if (dy & 1) != 0
            ((lc - c)...lx_end).each do |dx|
              next if (dx & 1) != 0
              ci = (dy >> 1) * 8 + (dx >> 1)
              luma_tx_types[ci] = lt if ci < 64
            end
          end
        end

        # Decode chroma U and V transform blocks
        if has_chroma
          cr = r & ~1
          cc = c & ~1
          ctr = (cr - @mi_row_start) >> 1
          ctc = (cc - @mi_col_start) >> 1
          uv_bw4 = BLOCK_WIDTH[uv_bsize] >> 2
          uv_bh4 = BLOCK_HEIGHT[uv_bsize] >> 2
          uv_tw4 = TX_WIDTH[uv_tx_size] >> 2
          uv_th4 = TX_HEIGHT[uv_tx_size] >> 2
          { {1, dc_q_u, ac_q_u}, {2, dc_q_v, ac_q_v} }.each do |pl, dq, aq|
            by4 = 0
            while by4 < uv_bh4 && ((cr >> 1) + by4) < ((@fh.mi_rows + 1) >> 1)
              bx4 = 0
              while bx4 < uv_bw4 && ((cc >> 1) + bx4) < ((@fh.mi_cols + 1) >> 1)
                ci = Math.min(by4, 7) * 8 + Math.min(bx4, 7)
                decode_inter_tx_block(pl, cr + by4 * 2, cc + bx4 * 2, ctr + by4, ctc + bx4, uv_tx_size, uv_bsize, lossless, q_idx, dq, aq, luma_tx_types[ci])
                bx4 += uv_tw4
              end
              by4 += uv_th4
            end
          end
        end
      end

      # 10. Update neighbor contexts & FrameBuffer MI arrays
      w_end = Math.min(tc + bw_mi, @above_intra.size)
      h_end = Math.min(tr + bh_mi, @left_intra.size)
      tx_w_ctx = (TX_WIDTH_LOG2[max_tx] - 2).to_u8
      tx_h_ctx = (TX_HEIGHT_LOG2[max_tx] - 2).to_u8
      (tc...w_end).each do |i|
        @above_skip[i] = skip ? 1_u8 : 0_u8
        @above_skip_mode[i] = skip_mode ? 1_u8 : 0_u8
        @above_intra[i] = 0_u8
        @above_comp[i] = is_comp ? 1_u8 : 0_u8
        @above_ref0[i] = ref0.to_i8
        @above_ref1[i] = ref1.to_i8
        @above_filter[0][i] = filter_v.to_u8
        @above_filter[1][i] = filter_h.to_u8
        @above_tx[i] = MI_WIDTH_LOG2[bsize].to_u8
        @above_vartx[i] = MI_WIDTH_LOG2[bsize].to_u8 if skip
        @above_ymode[i] = DC_PRED.to_u8
        @above_pal_y[i] = 0_u8
      end
      (tr...h_end).each do |i|
        @left_skip[i] = skip ? 1_u8 : 0_u8
        @left_skip_mode[i] = skip_mode ? 1_u8 : 0_u8
        @left_intra[i] = 0_u8
        @left_comp[i] = is_comp ? 1_u8 : 0_u8
        @left_ref0[i] = ref0.to_i8
        @left_ref1[i] = ref1.to_i8
        @left_filter[0][i] = filter_v.to_u8
        @left_filter[1][i] = filter_h.to_u8
        @left_tx[i] = MI_HEIGHT_LOG2[bsize].to_u8
        @left_vartx[i] = MI_HEIGHT_LOG2[bsize].to_u8 if skip
        @left_ymode[i] = DC_PRED.to_u8
        @left_pal_y[i] = 0_u8
      end

      r_end = Math.min(r + bh_mi, @fb.mi_rows)
      c_end = Math.min(c + bw_mi, @fb.mi_cols)
      dlf = StaticArray[@delta_lf[0].to_i8, @delta_lf[1].to_i8, @delta_lf[2].to_i8, @delta_lf[3].to_i8]
      (r...r_end).each do |rr|
        row_off = rr * @fb.mi_cols
        (c...c_end).each do |cc_i|
          idx = row_off + cc_i
          @fb.mi_bsize[idx] = bsize.to_u8
          @fb.mi_skip[idx] = skip ? 1_u8 : 0_u8
          @fb.mi_is_inter[idx] = 1_u8
          @fb.mi_y_mode[idx] = y_mode.to_u8
          @fb.mi_ref0[idx] = ref0.to_i8
          @fb.mi_ref1[idx] = ref1.to_i8
          @fb.mi_mv0_row[idx] = mv0_r.to_i16
          @fb.mi_mv0_col[idx] = mv0_c.to_i16
          @fb.mi_mv1_row[idx] = mv1_r.to_i16
          @fb.mi_mv1_col[idx] = mv1_c.to_i16
          @fb.mi_uv_tx_size[idx] = uv_tx_size.to_u8
          @fb.mi_seg_id[idx] = seg_id.to_u8
          @fb.mi_delta_lf[idx] = dlf
        end
      end
    end

    # Recursive variable-TX split tree reader (reads ALL split flags before any coeffs)
    private def read_inter_vartx_tree(
      r : Int32,
      c : Int32,
      tr : Int32,
      tc : Int32,
      tx_size : Int32,
      depth : Int32,
      leaves : Array({Int32, Int32, Int32, Int32, Int32}),
    ) : Nil
      return if r >= @fh.mi_rows || c >= @fh.mi_cols

      tx_max = TX_SIZE_SQR_UP[tx_size]
      lw = TX_WIDTH_LOG2[tx_size] - 2
      lh = TX_HEIGHT_LOG2[tx_size] - 2
      is_split = false

      if depth < 2 && tx_size > TX_4X4
        cat = 2 * (TX_64X64 - tx_max) - depth
        a = @above_vartx[tc].to_i32 < lw ? 1 : 0
        l = @left_vartx[tr].to_i32 < lh ? 1 : 0
        is_split = @ec.read_bool_adapt(@cdf.txpart(cat, a + l)) != 0
      end

      if is_split
        sub = SPLIT_TX_SIZE[tx_size]
        sw = TX_WIDTH[sub] >> 2
        sh = TX_HEIGHT[sub] >> 2
        tw = TX_WIDTH[tx_size] >> 2
        th = TX_HEIGHT[tx_size] >> 2

        by = 0
        while by < th && (r + by) < @fh.mi_rows
          bx = 0
          while bx < tw && (c + bx) < @fh.mi_cols
            read_inter_vartx_tree(r + by, c + bx, tr + by, tc + bx, sub, depth + 1, leaves)
            bx += sw
          end
          by += sh
        end
      else
        tw = TX_WIDTH[tx_size] >> 2
        th = TX_HEIGHT[tx_size] >> 2
        leaves << {r, c, tr, tc, tx_size}
        fill_mi_tx_size(r, c, tw, th, tx_size)
        w_end = Math.min(tc + tw, @above_vartx.size)
        h_end = Math.min(tr + th, @left_vartx.size)
        (tc...w_end).each { |i| @above_vartx[i] = lw.to_u8 }
        (tr...h_end).each { |i| @left_vartx[i] = lh.to_u8 }
      end
    end

    private def decode_inter_tx_block(
      plane : Int32,
      r : Int32,
      c : Int32,
      tr : Int32,
      tc : Int32,
      tx_size : Int32,
      bsize : Int32,
      lossless : Bool,
      q_idx : Int32,
      dc_q : Int32,
      ac_q : Int32,
      luma_tx_type : Int32 = DCT_DCT,
    ) : Int32
      tw = TX_WIDTH[tx_size]
      th = TX_HEIGHT[tx_size]
      tw4 = tw >> 2
      th4 = th >> 2

      a_lvl = 0
      a_dc = 0
      tw4.times do |i|
        if tc + i < @above_level[plane].size
          a_lvl |= @above_level[plane][tc + i].to_i32
          a_dc += @above_dc[plane][tc + i].to_i32
        end
      end
      l_lvl = 0
      l_dc = 0
      th4.times do |i|
        if tr + i < @left_level[plane].size
          l_lvl |= @left_level[plane][tr + i].to_i32
          l_dc += @left_dc[plane][tr + i].to_i32
        end
      end

      eob, tx_type, cul_level, dc_cat = CoeffDecoder.decode_coeffs(
        @ec, @cdf, plane, tx_size, bsize,
        true, DC_PRED, @fh.reduced_tx_set, lossless,
        q_idx, dc_q, ac_q,
        a_lvl, l_lvl, a_dc, l_dc,
        @coeffs.to_unsafe, @levels.to_unsafe,
        luma_tx_type,
      )

      if eob > 0
        sub = plane > 0 ? 1 : 0
        plane_bytes = plane == 0 ? @fb.y_plane : (plane == 1 ? @fb.u_plane : @fb.v_plane)
        stride = plane == 0 ? @fb.y_stride : @fb.uv_stride
        px = (c * 4) >> sub
        py = (r * 4) >> sub
        dst = plane_bytes.to_unsafe + py * stride + px
        Transforms.inverse_transform_add(
          @coeffs.to_unsafe, tx_size, tx_type, lossless,
          dst, stride, @tx_tmp.to_unsafe,
        )
      end

      dc_val_ctx = dc_cat == 1 ? -1_i8 : (dc_cat == 2 ? 1_i8 : 0_i8)
      tw4.times do |i|
        if tc + i < @above_level[plane].size
          @above_level[plane][tc + i] = cul_level.to_u8
          @above_dc[plane][tc + i] = dc_val_ctx
        end
      end
      th4.times do |i|
        if tr + i < @left_level[plane].size
          @left_level[plane][tr + i] = cul_level.to_u8
          @left_dc[plane][tr + i] = dc_val_ctx
        end
      end
      tx_type
    end

    private def predict_inter_plane(
      plane : Int32,
      r : Int32,
      c : Int32,
      bsize : Int32,
      ref_fb0 : FrameBuffer,
      ref_fb1 : FrameBuffer,
      is_comp : Bool,
      mv0_r : Int32,
      mv0_c : Int32,
      mv1_r : Int32,
      mv1_c : Int32,
      filter_h : Int32,
      filter_v : Int32,
    ) : Nil
      sub = plane > 0 ? 1 : 0
      bw = BLOCK_WIDTH[bsize]
      bh = BLOCK_HEIGHT[bsize]
      x0 = (c * 4) >> sub
      y0 = (r * 4) >> sub

      dst_bytes = plane == 0 ? @fb.y_plane : (plane == 1 ? @fb.u_plane : @fb.v_plane)
      dst_stride = plane == 0 ? @fb.y_stride : @fb.uv_stride
      dst = dst_bytes.to_unsafe + y0 * dst_stride + x0

      ref0_bytes = plane == 0 ? ref_fb0.y_plane : (plane == 1 ? ref_fb0.u_plane : ref_fb0.v_plane)
      ref0_stride = plane == 0 ? ref_fb0.y_stride : ref_fb0.uv_stride
      ref0_w = plane == 0 ? ref_fb0.width : ref_fb0.uv_width
      ref0_h = plane == 0 ? ref_fb0.height : ref_fb0.uv_height

      if is_comp
        ref1_bytes = plane == 0 ? ref_fb1.y_plane : (plane == 1 ? ref_fb1.u_plane : ref_fb1.v_plane)
        ref1_stride = plane == 0 ? ref_fb1.y_stride : ref_fb1.uv_stride
        ref1_w = plane == 0 ? ref_fb1.width : ref_fb1.uv_width
        ref1_h = plane == 0 ? ref_fb1.height : ref_fb1.uv_height

        InterPred.predict_compound(
          ref0_bytes, ref0_stride, ref0_w, ref0_h,
          ref1_bytes, ref1_stride, ref1_w, ref1_h,
          dst, dst_stride, x0, y0, bw, bh,
          mv0_r, mv0_c, mv1_r, mv1_c,
          plane, filter_h, filter_v, 8, 8,
          @inter_buf0.to_unsafe, @inter_buf1.to_unsafe, @inter_htmp.to_unsafe,
        )
      else
        InterPred.predict_single(
          ref0_bytes, ref0_stride, ref0_w, ref0_h,
          dst, dst_stride, x0, y0, bw, bh,
          mv0_r, mv0_c, plane, filter_h, filter_v,
          @inter_buf0.to_unsafe, @inter_htmp.to_unsafe,
        )
      end
    end

    # OBMC causal blending (AV1 Spec Section 7.11.3.9)
    private def apply_obmc_plane(plane : Int32, r : Int32, c : Int32, bsize : Int32, avail_u : Bool, avail_l : Bool) : Nil
      sub = plane > 0 ? 1 : 0
      bw = BLOCK_WIDTH[bsize]
      bh = BLOCK_HEIGHT[bsize]
      x0 = (c * 4) >> sub
      y0 = (r * 4) >> sub
      dst_bytes = plane == 0 ? @fb.y_plane : (plane == 1 ? @fb.u_plane : @fb.v_plane)
      dst_stride = plane == 0 ? @fb.y_stride : @fb.uv_stride

      # Top edge blending
      if avail_u
        overlap_h = Math.min(bh >> 1, 32 >> sub)
        step_mi = Math.max(2, 1 << sub)
        step_px = (step_mi * 4) >> sub
        max_nb = Math.min(bw // step_px, 4)
        bx = 0
        nb = 0
        while bx < bw && nb < max_nb
          mi_c = c + ((bx << sub) >> 2)
          break if mi_c >= @mi_col_end
          idx = (r - 1) * @fb.mi_cols + mi_c
          if @fb.mi_is_inter[idx] != 0_u8
            nref = @fb.mi_ref0[idx].to_i32
            if nref >= LAST_FRAME
              rfb = @ref_frames[@fh.ref_frame_idx[nref - LAST_FRAME]].not_nil!
              rp = plane == 0 ? rfb.y_plane : (plane == 1 ? rfb.u_plane : rfb.v_plane)
              rs = plane == 0 ? rfb.y_stride : rfb.uv_stride
              rw = plane == 0 ? rfb.width : rfb.uv_width
              rh = plane == 0 ? rfb.height : rfb.uv_height
              w_slice = Math.min(step_px, bw - bx)
              InterPred.convolve_2d_raw(
                rp, rs, rw, rh, x0 + bx, y0, w_slice, overlap_h,
                @fb.mi_mv0_row[idx].to_i32, @fb.mi_mv0_col[idx].to_i32,
                plane, EIGHTTAP_REGULAR, EIGHTTAP_REGULAR,
                @inter_buf0.to_unsafe, @inter_htmp.to_unsafe,
              )
              InterPred.blend_obmc_above(dst_bytes.to_unsafe + y0 * dst_stride + x0 + bx, dst_stride, @inter_buf0.to_unsafe, w_slice, overlap_h)
            end
          end
          bx += step_px
          nb += 1
        end
      end

      # Left edge blending
      if avail_l
        overlap_w = Math.min(bw >> 1, 32 >> sub)
        step_mi = Math.max(2, 1 << sub)
        step_px = (step_mi * 4) >> sub
        max_nb = Math.min(bh // step_px, 4)
        by = 0
        nb = 0
        while by < bh && nb < max_nb
          mi_r = r + ((by << sub) >> 2)
          break if mi_r >= @mi_row_end
          idx = mi_r * @fb.mi_cols + (c - 1)
          if @fb.mi_is_inter[idx] != 0_u8
            nref = @fb.mi_ref0[idx].to_i32
            if nref >= LAST_FRAME
              rfb = @ref_frames[@fh.ref_frame_idx[nref - LAST_FRAME]].not_nil!
              rp = plane == 0 ? rfb.y_plane : (plane == 1 ? rfb.u_plane : rfb.v_plane)
              rs = plane == 0 ? rfb.y_stride : rfb.uv_stride
              rw = plane == 0 ? rfb.width : rfb.uv_width
              rh = plane == 0 ? rfb.height : rfb.uv_height
              h_slice = Math.min(step_px, bh - by)
              InterPred.convolve_2d_raw(
                rp, rs, rw, rh, x0, y0 + by, overlap_w, h_slice,
                @fb.mi_mv0_row[idx].to_i32, @fb.mi_mv0_col[idx].to_i32,
                plane, EIGHTTAP_REGULAR, EIGHTTAP_REGULAR,
                @inter_buf0.to_unsafe, @inter_htmp.to_unsafe,
              )
              InterPred.blend_obmc_left(dst_bytes.to_unsafe + (y0 + by) * dst_stride + x0, dst_stride, @inter_buf0.to_unsafe, overlap_w, h_slice)
            end
          end
          by += step_px
          nb += 1
        end
      end
    end

    private def clear_level_ctxs(plane : Int32, tr : Int32, tc : Int32, w4 : Int32, h4 : Int32) : Nil
      w_end = Math.min(tc + w4, @above_level[plane].size)
      h_end = Math.min(tr + h4, @left_level[plane].size)
      (tc...w_end).each do |i|
        @above_level[plane][i] = 0_u8
        @above_dc[plane][i] = 0_i8
      end
      (tr...h_end).each do |i|
        @left_level[plane][i] = 0_u8
        @left_dc[plane][i] = 0_i8
      end
    end

    private def fill_mi_tx_size(r : Int32, c : Int32, tw : Int32, th : Int32, tx_size : Int32) : Nil
      r_end = Math.min(r + th, @fb.mi_rows)
      c_end = Math.min(c + tw, @fb.mi_cols)
      t = tx_size.to_u8
      (r...r_end).each do |rr|
        row_off = rr * @fb.mi_cols
        (c...c_end).each do |cc|
          @fb.mi_tx_size[row_off + cc] = t
        end
      end
    end
  end
end
