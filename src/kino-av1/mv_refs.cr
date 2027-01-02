module Kino::AV1
  # Motion vector candidate in `ref_mv_stack`.
  struct CandidateMV
    property row0 : Int32 = 0
    property col0 : Int32 = 0
    property row1 : Int32 = 0
    property col1 : Int32 = 0
    property weight : Int32 = 0

    def initialize(@row0 = 0, @col0 = 0, @row1 = 0, @col1 = 0, @weight = 0)
    end
  end

  # Result of `MvRefs.find_mv_stack` (AV1 Spec Section 7.10.2).
  struct MvStackResult
    property stack : StaticArray(CandidateMV, 8) = StaticArray(CandidateMV, 8).new(CandidateMV.new)
    property count : Int32 = 0
    property newmv_ctx : Int32 = 0
    property zeromv_ctx : Int32 = 0
    property refmv_ctx : Int32 = 0
    property global_row0 : Int32 = 0
    property global_col0 : Int32 = 0
    property global_row1 : Int32 = 0
    property global_col1 : Int32 = 0
  end

  # Temporal Motion Field Projection (AV1 Spec Section 7.9) and MV Reference Stack
  # Construction (AV1 Spec Section 7.10).
  module MvRefs
    include Constants

    # Reciprocal lookup table for `get_mv_projection`: Div_Mult[d] = round(16384 / d) for d = 1..31
    DIV_MULT = StaticArray[
      0, 16384, 8192, 5461, 4096, 3276, 2730, 2340,
      2048, 1820, 1638, 1489, 1365, 1260, 1170, 1092,
      1024, 963, 910, 862, 819, 780, 744, 712,
      682, 655, 630, 606, 585, 564, 546, 528,
    ]

    # Precomputed temporal motion field for a single frame (8x8 block grid).
    class MotionField
      getter w8 : Int32
      getter h8 : Int32
      # Indexed by `(ref - 1) * w8 * h8 + y8 * w8 + x8`
      getter valid : Array(Bool)
      getter mv_row : Array(Int16)
      getter mv_col : Array(Int16)

      def initialize(@w8 : Int32, @h8 : Int32)
        n = 7 * @w8 * @h8
        @valid = Array(Bool).new(n, false)
        @mv_row = Array(Int16).new(n, 0_i16)
        @mv_col = Array(Int16).new(n, 0_i16)
      end

      def get(ref : Int32, y8 : Int32, x8 : Int32) : {Bool, Int32, Int32}
        return {false, 0, 0} if ref < 1 || ref > 7 || y8 < 0 || y8 >= @h8 || x8 < 0 || x8 >= @w8
        idx = (ref - 1) * @w8 * @h8 + y8 * @w8 + x8
        {@valid[idx], @mv_row[idx].to_i32, @mv_col[idx].to_i32}
      end

      def set(ref : Int32, y8 : Int32, x8 : Int32, r : Int32, c : Int32) : Nil
        idx = (ref - 1) * @w8 * @h8 + y8 * @w8 + x8
        @valid[idx] = true
        @mv_row[idx] = r.to_i16
        @mv_col[idx] = c.to_i16
      end
    end

    # AV1 Spec Section 7.9.4: get_mv_projection(mv, num, den)
    @[AlwaysInline]
    def self.project_mv(mv : Int32, num : Int32, den : Int32) : Int32
      clamped_num = Constants.clamp(num, -31, 31)
      v = mv * clamped_num * DIV_MULT[den]
      Constants.clamp(Constants.round2_signed(v, 14), -16383, 16383)
    end

    # AV1 Spec Section 7.9.2: setup_motion_field()
    def self.setup_motion_field(
      seq : SequenceHeader,
      fh : FullFrameHeader,
      ref_frames : Array(FrameBuffer?),
    ) : MotionField?
      return nil unless fh.use_ref_frame_mvs && seq.enable_order_hint?

      w8 = (fh.mi_cols + 1) >> 1
      h8 = (fh.mi_rows + 1) >> 1
      mf = MotionField.new(w8, h8)
      oh_bits = seq.order_hint_bits.to_i32

      cur_gold_hint = fh.ref_order_hint[fh.ref_frame_idx[GOLDEN_FRAME - LAST_FRAME]]

      # Up to 3 reference frames projected in spec priority order
      projected = 0

      # 1. LAST_FRAME (if its ALTREF order_hint != current GOLDEN order_hint)
      last_slot = fh.ref_frame_idx[LAST_FRAME - LAST_FRAME]
      if last_fb = ref_frames[last_slot]
        if last_fb.valid && last_fb.width == fh.frame_width && last_fb.height == fh.frame_height && !last_fb.frame_type.key_frame?
          last_alt_hint = last_fb.ref_order_hint[ALTREF_FRAME]
          if last_alt_hint != cur_gold_hint
            if project_ref_frame(mf, fh, last_fb, -1, oh_bits)
              projected += 1
            end
          end
        end
      end

      # 2. Backward refs: BWDREF, ALTREF2, ALTREF
      {BWDREF_FRAME, ALTREF2_FRAME, ALTREF_FRAME}.each do |rf|
        break if projected >= 3
        slot = fh.ref_frame_idx[rf - LAST_FRAME]
        if rfb = ref_frames[slot]
          if rfb.valid && rfb.width == fh.frame_width && rfb.height == fh.frame_height && !rfb.frame_type.key_frame?
            if Constants.get_relative_dist(rfb.order_hint, fh.order_hint, oh_bits, true) > 0
              if project_ref_frame(mf, fh, rfb, 1, oh_bits)
                projected += 1
              end
            end
          end
        end
      end

      # 3. LAST2_FRAME
      if projected < 3
        slot = fh.ref_frame_idx[LAST2_FRAME - LAST_FRAME]
        if rfb = ref_frames[slot]
          if rfb.valid && rfb.width == fh.frame_width && rfb.height == fh.frame_height && !rfb.frame_type.key_frame?
            project_ref_frame(mf, fh, rfb, -1, oh_bits)
          end
        end
      end

      mf
    end

    private def self.project_ref_frame(
      mf : MotionField,
      fh : FullFrameHeader,
      src_fb : FrameBuffer,
      dst_sign : Int32,
      oh_bits : Int32,
    ) : Bool
      cur_to_src = Constants.get_relative_dist(src_fb.order_hint, fh.order_hint, oh_bits, true)
      return false if cur_to_src.abs > 31 || cur_to_src == 0

      # Precompute cur_to_rf for each of the 7 refs
      ref_dists = StaticArray(Int32, 8).new(0)
      (LAST_FRAME..ALTREF_FRAME).each do |rf|
        slot = fh.ref_frame_idx[rf - LAST_FRAME]
        ref_dists[rf] = Constants.get_relative_dist(fh.order_hint, fh.ref_order_hint[slot], oh_bits, true)
      end

      w8 = mf.w8
      h8 = mf.h8
      h8.times do |y8|
        mi_r = Math.min(y8 * 2, src_fb.mi_rows - 1)
        w8.times do |x8|
          mi_c = Math.min(x8 * 2 + 1, src_fb.mi_cols - 1)
          idx = mi_r * src_fb.mi_cols + mi_c
          next if src_fb.mi_is_inter[idx] == 0_u8

          # AV1 Spec / dav1d save_tmvs: check ref1 first, then ref0; require past ref (src_dist > 0) and |mv| < 4096
          src_ref = NONE_FRAME
          mv_r = 0
          mv_c = 0
          src_dist = 0

          r1 = src_fb.mi_ref1[idx].to_i32
          if r1 >= LAST_FRAME
            d1 = Constants.get_relative_dist(src_fb.order_hint, src_fb.ref_order_hint[r1], oh_bits, true)
            mr1 = src_fb.mi_mv1_row[idx].to_i32
            mc1 = src_fb.mi_mv1_col[idx].to_i32
            if d1 > 0 && d1 <= 31 && mr1.abs < 4096 && mc1.abs < 4096
              src_ref = r1
              mv_r = mr1
              mv_c = mc1
              src_dist = d1
            end
          end

          if src_ref < LAST_FRAME
            r0 = src_fb.mi_ref0[idx].to_i32
            if r0 >= LAST_FRAME
              d0 = Constants.get_relative_dist(src_fb.order_hint, src_fb.ref_order_hint[r0], oh_bits, true)
              mr0 = src_fb.mi_mv0_row[idx].to_i32
              mc0 = src_fb.mi_mv0_col[idx].to_i32
              if d0 > 0 && d0 <= 31 && mr0.abs < 4096 && mc0.abs < 4096
                src_ref = r0
                mv_r = mr0
                mv_c = mc0
                src_dist = d0
              end
            end
          end
          next if src_ref < LAST_FRAME

          # Project position into current frame:
          # cur_to_src = relative_dist(src, cur) is >0 for backward refs, <0 for forward refs.
          pos_r = project_mv(mv_r, cur_to_src, src_dist)
          pos_c = project_mv(mv_c, cur_to_src, src_dist)

          # Truncate toward zero (AV1 Spec Section 7.9.3 / dav1d load_tmvs_c: apply_sign(abs(offset) >> 6, ...))
          dy8 = pos_r >= 0 ? (pos_r >> 6) : -((-pos_r) >> 6)
          dx8 = pos_c >= 0 ? (pos_c >> 6) : -((-pos_c) >> 6)

          ty8 = y8 + dy8
          tx8 = x8 + dx8

          # Must stay within same 64x64 SB row (8 x 8x8) and [-8, +16) col window
          base_y8 = y8 & ~7
          base_x8 = x8 & ~7
          next if ty8 < base_y8 || ty8 >= base_y8 + 8 || ty8 >= h8
          next if tx8 < base_x8 - 8 || tx8 >= base_x8 + 16 || tx8 < 0 || tx8 >= w8

          # Project MV to each of the 7 reference frames
          (LAST_FRAME..ALTREF_FRAME).each do |rf|
            rd = ref_dists[rf]
            next if rd == 0 || rd.abs > 31
            pr = project_mv(mv_r, rd, src_dist)
            pc = project_mv(mv_c, rd, src_dist)
            mf.set(rf, ty8, tx8, pr, pc)
          end
        end
      end
      true
    end

    # AV1 Spec Section 5.11.29: lower_mv_precision()
    @[AlwaysInline]
    def self.fix_mv_precision(fh : FullFrameHeader, v : Int32) : Int32
      if fh.force_integer_mv
        (v - (v >> 31) + 3) & ~7
      elsif !fh.allow_high_precision_mv
        (v - (v >> 31)) & ~1
      else
        v
      end
    end

    # AV1 Spec Section 7.10.2.13: clamp_mv_row / clamp_mv_col
    @[AlwaysInline]
    def self.clamp_mv_row(mv_row : Int32, mi_row : Int32, bh_mi : Int32, mi_rows : Int32) : Int32
      min_r = -((mi_row + bh_mi + 4) * 32)
      max_r = (mi_rows - mi_row + 4) * 32
      Constants.clamp(mv_row, min_r, max_r)
    end

    @[AlwaysInline]
    def self.clamp_mv_col(mv_col : Int32, mi_col : Int32, bw_mi : Int32, mi_cols : Int32) : Int32
      min_c = -((mi_col + bw_mi + 4) * 32)
      max_c = (mi_cols - mi_col + 4) * 32
      Constants.clamp(mv_col, min_c, max_c)
    end

    # AV1 Spec Section 7.10.2: find_mv_stack()
    def self.find_mv_stack(
      fb : FrameBuffer,
      fh : FullFrameHeader,
      mf : MotionField?,
      mi_row : Int32,
      mi_col : Int32,
      bsize : Int32,
      ref0 : Int32,
      ref1 : Int32,
      tile_r0 : Int32,
      tile_r1 : Int32,
      tile_c0 : Int32,
      tile_c1 : Int32,
      is_compound : Bool,
    ) : MvStackResult
      res = MvStackResult.new
      bw_mi = 1 << MI_WIDTH_LOG2[bsize]
      bh_mi = 1 << MI_HEIGHT_LOG2[bsize]
      w4 = Math.min(Math.min(bw_mi, 16), tile_c1 - mi_col)
      h4 = Math.min(Math.min(bh_mi, 16), tile_r1 - mi_row)

      # Global MVs (always 0,0 for GM_IDENTITY)
      res.global_row0, res.global_col0 = setup_global_mv(fh, ref0, mi_row, mi_col, bsize)
      if is_compound
        res.global_row1, res.global_col1 = setup_global_mv(fh, ref1, mi_row, mi_col, bsize)
      end

      stack = StaticArray(CandidateMV, 8).new(CandidateMV.new)
      num_found = 0
      have_newmv = 0
      have_row_mvs = 0
      have_col_mvs = 0

      # Helper: add a candidate MV to the stack (merging weights if duplicate; clamping is done at the end)
      add_cand = ->(r0 : Int32, c0 : Int32, r1 : Int32, c1 : Int32, w : Int32, is_new : Bool) {
        have_newmv = 1 if is_new
        num_found.times do |i|
          if stack[i].row0 == r0 && stack[i].col0 == c0 && (!is_compound || (stack[i].row1 == r1 && stack[i].col1 == c1))
            cand = stack[i]
            cand.weight += w
            stack[i] = cand
            return
          end
        end
        if num_found < 8
          stack[num_found] = CandidateMV.new(r0, c0, r1, c1, w)
          num_found += 1
        end
      }

      # Helper: inspect one MI position `(nr, nc)` with weight `w`
      inspect_mi = ->(nr : Int32, nc : Int32, w : Int32, check_new : Bool) : Bool {
        return false if nr < tile_r0 || nr >= tile_r1 || nc < tile_c0 || nc >= tile_c1
        idx = nr * fb.mi_cols + nc
        return false if fb.mi_is_inter[idx] == 0_u8
        mr0 = fb.mi_ref0[idx].to_i32
        mr1 = fb.mi_ref1[idx].to_i32
        mode = fb.mi_y_mode[idx].to_i32
        is_new = check_new && (mode == NEWMV || mode == NEW_NEWMV || mode == NEAREST_NEWMV || mode == NEW_NEARESTMV || mode == NEAR_NEWMV || mode == NEW_NEARMV)

        if is_compound
          if mr0 == ref0 && mr1 == ref1
            add_cand.call(fb.mi_mv0_row[idx].to_i32, fb.mi_mv0_col[idx].to_i32, fb.mi_mv1_row[idx].to_i32, fb.mi_mv1_col[idx].to_i32, w, is_new)
            return true
          elsif mr0 == ref1 && mr1 == ref0
            add_cand.call(fb.mi_mv1_row[idx].to_i32, fb.mi_mv1_col[idx].to_i32, fb.mi_mv0_row[idx].to_i32, fb.mi_mv0_col[idx].to_i32, w, is_new)
            return true
          end
        else
          matched = false
          if mr0 == ref0
            add_cand.call(fb.mi_mv0_row[idx].to_i32, fb.mi_mv0_col[idx].to_i32, 0, 0, w, is_new)
            matched = true
          end
          if mr1 == ref0
            add_cand.call(fb.mi_mv1_row[idx].to_i32, fb.mi_mv1_col[idx].to_i32, 0, 0, w, is_new)
            matched = true
          end
          return matched
        end
        false
      }

      # Helper: exact AV1 Spec / dav1d scan_row()
      scan_row = ->(nr : Int32, start_c : Int32, max_rows_rem : Int32, step : Int32, check_new : Bool) : Int32 {
        idx0 = nr * fb.mi_cols + start_c
        bs0 = fb.mi_bsize[idx0].to_i32
        cand_bw4 = 1 << MI_WIDTH_LOG2[bs0]
        cand_bh4 = 1 << MI_HEIGHT_LOG2[bs0]
        len = Math.max(step, Math.min(bw_mi, cand_bw4))

        if bw_mi <= cand_bw4
          weight = bw_mi == 1 ? 2 : Math.max(2, Math.min(2 * max_rows_rem, cand_bh4))
          if inspect_mi.call(nr, start_c, len * weight, check_new)
            have_row_mvs = 1
          end
          return weight >> 1
        end

        x = 0
        loop do
          if inspect_mi.call(nr, start_c + x, len * 2, check_new)
            have_row_mvs = 1
          end
          x += len
          return 1 if x >= w4 || start_c + x >= tile_c1
          idx = nr * fb.mi_cols + (start_c + x)
          cand_bw4 = 1 << MI_WIDTH_LOG2[fb.mi_bsize[idx].to_i32]
          len = Math.max(step, cand_bw4)
        end
      }

      # Helper: exact AV1 Spec / dav1d scan_col()
      scan_col = ->(nc : Int32, start_r : Int32, max_cols_rem : Int32, step : Int32, check_new : Bool) : Int32 {
        idx0 = start_r * fb.mi_cols + nc
        bs0 = fb.mi_bsize[idx0].to_i32
        cand_bw4 = 1 << MI_WIDTH_LOG2[bs0]
        cand_bh4 = 1 << MI_HEIGHT_LOG2[bs0]
        len = Math.max(step, Math.min(bh_mi, cand_bh4))

        if bh_mi <= cand_bh4
          weight = bh_mi == 1 ? 2 : Math.max(2, Math.min(2 * max_cols_rem, cand_bw4))
          if inspect_mi.call(start_r, nc, len * weight, check_new)
            have_col_mvs = 1
          end
          return weight >> 1
        end

        y = 0
        loop do
          if inspect_mi.call(start_r + y, nc, len * 2, check_new)
            have_col_mvs = 1
          end
          y += len
          return 1 if y >= h4 || start_r + y >= tile_r1
          idx = (start_r + y) * fb.mi_cols + nc
          cand_bh4 = 1 << MI_HEIGHT_LOG2[fb.mi_bsize[idx].to_i32]
          len = Math.max(step, cand_bh4)
        end
      }

      # 1. Scan row -1 (above)
      max_rows = 0
      n_rows = -1
      if mi_row > tile_r0
        max_rows = Math.min((mi_row - tile_r0 + 1) >> 1, 2 + (bh_mi > 1 ? 1 : 0))
        n_rows = scan_row.call(mi_row - 1, mi_col, max_rows, bw_mi >= 16 ? 4 : 1, true)
      end

      # 2. Scan col -1 (left)
      max_cols = 0
      n_cols = -1
      if mi_col > tile_c0
        max_cols = Math.min((mi_col - tile_c0 + 1) >> 1, 2 + (bw_mi > 1 ? 1 : 0))
        n_cols = scan_col.call(mi_col - 1, mi_row, max_cols, bh_mi >= 16 ? 4 : 1, true)
      end

      # 3. Top-right point (-1, bw_mi)
      if n_rows >= 0 && mi_col + bw_mi < tile_c1 && Math.max(bw_mi, bh_mi) <= 16
        if inspect_mi.call(mi_row - 1, mi_col + bw_mi, 4, true)
          have_row_mvs = 1
        end
      end

      nearest_match = have_row_mvs + have_col_mvs
      nearest_count = num_found
      # AV1 Spec Section 7.10.2.12: nearest candidates carry REF_CAT_LEVEL (640) weight bonus
      nearest_count.times do |i|
        c_mv = stack[i]
        c_mv.weight += 640
        stack[i] = c_mv
      end

      # 4. Temporal MV candidates from MotionField (if use_ref_frame_mvs)
      zeromv_ctx = fh.use_ref_frame_mvs ? 1 : 0
      if mf
        add_tpl = ->(dr : Int32, dc : Int32, is_first : Bool) : Bool {
          y8 = (mi_row + dr) >> 1
          x8 = (mi_col + dc) >> 1
          if is_compound
            v0, r0, c0 = mf.get(ref0, y8, x8)
            v1, r1, c1 = mf.get(ref1, y8, x8)
            if v0 && v1
              r0 = fix_mv_precision(fh, r0); c0 = fix_mv_precision(fh, c0)
              r1 = fix_mv_precision(fh, r1); c1 = fix_mv_precision(fh, c1)
              add_cand.call(r0, c0, r1, c1, 2, false)
              return true
            end
          else
            v0, r0, c0 = mf.get(ref0, y8, x8)
            if v0
              r0 = fix_mv_precision(fh, r0); c0 = fix_mv_precision(fh, c0)
              if is_first
                zeromv_ctx = ((r0 - res.global_row0).abs >= 16 || (c0 - res.global_col0).abs >= 16) ? 1 : 0
              end
              add_cand.call(r0, c0, 0, 0, 2, false)
              return true
            end
          end
          false
        }

        tpl_w = Math.min(bw_mi, 16)
        tpl_h = Math.min(bh_mi, 16)
        add_tpl.call(0, 0, true)

        step_h = bw_mi >= 16 ? 4 : 2
        step_v = bh_mi >= 16 ? 4 : 2
        r_step = 0
        while r_step < tpl_h
          c_step = 0
          while c_step < tpl_w
            add_tpl.call(r_step, c_step, false) unless r_step == 0 && c_step == 0
            c_step += step_h
          end
          r_step += step_v
        end
        if Math.min(bw_mi, bh_mi) >= 2 && Math.max(bw_mi, bh_mi) < 16
          by8 = mi_row >> 1
          bx8 = mi_col >> 1
          bw8 = bw_mi >> 1
          bh8 = bh_mi >> 1
          sb_y8_end = Math.min(tile_r1 >> 1, (by8 & ~7) + 8)
          sb_x8_start = Math.max(tile_c0 >> 1, bx8 & ~7)
          sb_x8_end = Math.min(tile_c1 >> 1, (bx8 & ~7) + 8)
          has_bottom = by8 + bh8 < sb_y8_end
          if has_bottom && bx8 - 1 >= sb_x8_start
            add_tpl.call(bh_mi, -2, false)
          end
          if bx8 + bw8 < sb_x8_end
            add_tpl.call(bh_mi, bw_mi, false) if has_bottom
            add_tpl.call(bh_mi - 2, bw_mi, false) if by8 + bh8 - 1 < sb_y8_end
          end
        end
      end

      # 5. Secondary spatial positions: top-left (-1, -1) and outer rows/cols (n = 2, 3)
      if n_rows >= 0 && n_cols >= 0
        have_row_mvs = 1 if inspect_mi.call(mi_row - 1, mi_col - 1, 4, false)
      end
      (2..3).each do |n|
        if n_rows >= 0 && n > n_rows && n <= max_rows
          nr = ((mi_row - 2 * n + 1) | 1)
          if nr >= tile_r0
            n_rows += scan_row.call(nr, mi_col | 1, 1 + max_rows - n, bw_mi >= 16 ? 4 : 2, false)
          end
        end
        if n_cols >= 0 && n > n_cols && n <= max_cols
          nc = ((mi_col - 2 * n + 1) | 1)
          if nc >= tile_c0
            n_cols += scan_col.call(nc, mi_row | 1, 1 + max_cols - n, bh_mi >= 16 ? 4 : 2, false)
          end
        end
      end

      ref_match_count = have_row_mvs + have_col_mvs

      # Sort nearest_count entries by weight DESC, then remaining entries by weight DESC
      sort_range(stack.to_unsafe, 0, nearest_count)
      sort_range(stack.to_unsafe, nearest_count, num_found)

      # Derive refmv_ctx & newmv_ctx (exact AV1 Spec Section 7.10.2.12 / dav1d refmvs.c)
      case nearest_match
      when 0
        res.refmv_ctx = Math.min(2, ref_match_count)
        res.newmv_ctx = ref_match_count > 0 ? 1 : 0
      when 1
        res.refmv_ctx = Math.min(ref_match_count * 3, 4)
        res.newmv_ctx = 3 - have_newmv
      else
        res.refmv_ctx = 5
        res.newmv_ctx = 5 - have_newmv
      end
      res.zeromv_ctx = zeromv_ctx

      # 6. Extended candidates from non-matching neighbor refs when num_found < 2
      if num_found < 2
        sign_bias = fh.ref_frame_sign_bias
        sz4 = Math.min(w4, h4)

        if is_compound
          same = StaticArray(CandidateMV, 4).new(CandidateMV.new)
          same_cnt = StaticArray(Int32, 4).new(0)
          sign0 = sign_bias[ref0]
          sign1 = sign_bias[ref1]
          add_comp_ext = ->(nr : Int32, nc : Int32) {
            idx = nr * fb.mi_cols + nc
            return if fb.mi_is_inter[idx] == 0_u8
            2.times do |k|
              cr = k == 0 ? fb.mi_ref0[idx].to_i32 : fb.mi_ref1[idx].to_i32
              break if cr < LAST_FRAME
              mr = k == 0 ? fb.mi_mv0_row[idx].to_i32 : fb.mi_mv1_row[idx].to_i32
              mc = k == 0 ? fb.mi_mv0_col[idx].to_i32 : fb.mi_mv1_col[idx].to_i32
              if cr == ref0
                if same_cnt[0] < 2
                  c_s = same[same_cnt[0]]; c_s.row0 = mr; c_s.col0 = mc; same[same_cnt[0]] = c_s
                  same_cnt[0] += 1
                end
                if same_cnt[3] < 2
                  fl = (sign1 ^ sign_bias[cr]) != 0 ? -1 : 1
                  c_d = same[2 + same_cnt[3]]; c_d.row1 = mr * fl; c_d.col1 = mc * fl; same[2 + same_cnt[3]] = c_d
                  same_cnt[3] += 1
                end
              elsif cr == ref1
                if same_cnt[1] < 2
                  c_s = same[same_cnt[1]]; c_s.row1 = mr; c_s.col1 = mc; same[same_cnt[1]] = c_s
                  same_cnt[1] += 1
                end
                if same_cnt[2] < 2
                  fl = (sign0 ^ sign_bias[cr]) != 0 ? -1 : 1
                  c_d = same[2 + same_cnt[2]]; c_d.row0 = mr * fl; c_d.col0 = mc * fl; same[2 + same_cnt[2]] = c_d
                  same_cnt[2] += 1
                end
              else
                if same_cnt[2] < 2
                  fl = (sign0 ^ sign_bias[cr]) != 0 ? -1 : 1
                  c_d = same[2 + same_cnt[2]]; c_d.row0 = mr * fl; c_d.col0 = mc * fl; same[2 + same_cnt[2]] = c_d
                  same_cnt[2] += 1
                end
                if same_cnt[3] < 2
                  fl = (sign1 ^ sign_bias[cr]) != 0 ? -1 : 1
                  c_d = same[2 + same_cnt[3]]; c_d.row1 = mr * fl; c_d.col1 = mc * fl; same[2 + same_cnt[3]] = c_d
                  same_cnt[3] += 1
                end
              end
            end
          }

          if n_rows >= 0
            x = 0
            while x < sz4
              add_comp_ext.call(mi_row - 1, mi_col + x)
              x += 1 << MI_WIDTH_LOG2[fb.mi_bsize[(mi_row - 1) * fb.mi_cols + mi_col + x]]
            end
          end
          if n_cols >= 0
            y = 0
            while y < sz4
              add_comp_ext.call(mi_row + y, mi_col - 1)
              y += 1 << MI_HEIGHT_LOG2[fb.mi_bsize[(mi_row + y) * fb.mi_cols + mi_col - 1]]
            end
          end

          # Merge same/diff/tgmv for each ref (0 and 1)
          2.times do |k|
            m = same_cnt[k]
            if m < 2
              l = same_cnt[2 + k]
              if l > 0
                c_s = same[m]
                if k == 0
                  c_s.row0 = same[2].row0; c_s.col0 = same[2].col0
                else
                  c_s.row1 = same[2].row1; c_s.col1 = same[2].col1
                end
                same[m] = c_s
                m += 1
                if m < 2 && l >= 2
                  c_s2 = same[1]
                  if k == 0
                    c_s2.row0 = same[3].row0; c_s2.col0 = same[3].col0
                  else
                    c_s2.row1 = same[3].row1; c_s2.col1 = same[3].col1
                  end
                  same[1] = c_s2
                  m = 2
                end
              end
              while m < 2
                c_s = same[m]
                if k == 0
                  c_s.row0 = res.global_row0; c_s.col0 = res.global_col0
                else
                  c_s.row1 = res.global_row1; c_s.col1 = res.global_col1
                end
                same[m] = c_s
                m += 1
              end
            end
          end

          if num_found == 1
            pick = (stack[0].row0 == same[0].row0 && stack[0].col0 == same[0].col0 &&
                    stack[0].row1 == same[0].row1 && stack[0].col1 == same[0].col1) ? same[1] : same[0]
            pick.weight = 2
            stack[1] = pick
            num_found = 2
          else
            s0 = same[0]; s0.weight = 2; stack[0] = s0
            s1 = same[1]; s1.weight = 2; stack[1] = s1
            num_found = 2
          end
        else
          # Single-ref extended candidates
          sign0 = sign_bias[ref0]
          add_single_ext = ->(nr : Int32, nc : Int32) {
            idx = nr * fb.mi_cols + nc
            return if fb.mi_is_inter[idx] == 0_u8
            2.times do |k|
              cr = k == 0 ? fb.mi_ref0[idx].to_i32 : fb.mi_ref1[idx].to_i32
              break if cr < LAST_FRAME
              fl = (sign0 ^ sign_bias[cr]) != 0 ? -1 : 1
              mr = (k == 0 ? fb.mi_mv0_row[idx].to_i32 : fb.mi_mv1_row[idx].to_i32) * fl
              mc = (k == 0 ? fb.mi_mv0_col[idx].to_i32 : fb.mi_mv1_col[idx].to_i32) * fl
              dup = false
              num_found.times do |m|
                if stack[m].row0 == mr && stack[m].col0 == mc
                  dup = true
                  break
                end
              end
              unless dup
                stack[num_found] = CandidateMV.new(mr, mc, 0, 0, 2)
                num_found += 1
              end
            end
          }

          if n_rows >= 0
            x = 0
            while x < sz4 && num_found < 2
              add_single_ext.call(mi_row - 1, mi_col + x)
              x += 1 << MI_WIDTH_LOG2[fb.mi_bsize[(mi_row - 1) * fb.mi_cols + mi_col + x]]
            end
          end
          if n_cols >= 0
            y = 0
            while y < sz4 && num_found < 2
              add_single_ext.call(mi_row + y, mi_col - 1)
              y += 1 << MI_HEIGHT_LOG2[fb.mi_bsize[(mi_row + y) * fb.mi_cols + mi_col - 1]]
            end
          end
        end
      end

      # 7. Clamp all found candidates at the end (AV1 Spec Section 7.10.2.13)
      num_found.times do |i|
        c_mv = stack[i]
        c_mv.row0 = clamp_mv_row(c_mv.row0, mi_row, bh_mi, fh.mi_rows)
        c_mv.col0 = clamp_mv_col(c_mv.col0, mi_col, bw_mi, fh.mi_cols)
        if is_compound
          c_mv.row1 = clamp_mv_row(c_mv.row1, mi_row, bh_mi, fh.mi_rows)
          c_mv.col1 = clamp_mv_col(c_mv.col1, mi_col, bw_mi, fh.mi_cols)
        end
        stack[i] = c_mv
      end

      # True count of found candidates BEFORE padding fallback entries
      res.count = num_found

      # Fill fallback entries up to 2 using global_mv / (0, 0)
      while num_found < 2
        stack[num_found] = CandidateMV.new(res.global_row0, res.global_col0, res.global_row1, res.global_col1, 0)
        num_found += 1
      end

      res.stack = stack
      res
    end

    private def self.sort_range(ptr : Pointer(CandidateMV), start_i : Int32, end_i : Int32) : Nil
      return if end_i - start_i <= 1
      ((start_i + 1)...end_i).each do |i|
        key = ptr[i]
        j = i - 1
        while j >= start_i && ptr[j].weight < key.weight
          ptr[j + 1] = ptr[j]
          j -= 1
        end
        ptr[j + 1] = key
      end
    end

    private def self.setup_global_mv(fh : FullFrameHeader, ref : Int32, mi_row : Int32, mi_col : Int32, bsize : Int32) : {Int32, Int32}
      return {0, 0} if ref <= INTRA_FRAME || fh.gm_type[ref] == GM_IDENTITY
      params = fh.gm_params[ref]
      if fh.gm_type[ref] == GM_TRANSLATION
        r = params[1] >> (WARPEDMODEL_PREC_BITS - 3)
        c = params[0] >> (WARPEDMODEL_PREC_BITS - 3)
        return {r, c}
      end
      # Affine / rotzoom center MV
      bw = BLOCK_WIDTH[bsize]
      bh = BLOCK_HEIGHT[bsize]
      cx = mi_col * 4 + (bw >> 1)
      cy = mi_row * 4 + (bh >> 1)
      xc = (params[2].to_i64 * cx + params[3].to_i64 * cy + params[0].to_i64)
      yc = (params[4].to_i64 * cx + params[5].to_i64 * cy + params[1].to_i64)
      r = (((yc - (cy.to_i64 << WARPEDMODEL_PREC_BITS)) >> (WARPEDMODEL_PREC_BITS - 3))).to_i32
      c = (((xc - (cx.to_i64 << WARPEDMODEL_PREC_BITS)) >> (WARPEDMODEL_PREC_BITS - 3))).to_i32
      {r, c}
    end
  end
end
