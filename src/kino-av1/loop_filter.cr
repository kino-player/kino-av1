module Kino::AV1
  # AV1 Specification Section 7.14 Deblocking Loop Filter (8-bit 4:2:0).
  module LoopFilter
    include Constants

    @[AlwaysInline]
    private def self.clip_s8(v : Int32) : Int32
      v < -128 ? -128 : (v > 127 ? 127 : v)
    end

    @[AlwaysInline]
    private def self.clip_u8(v : Int32) : UInt8
      v < 0 ? 0_u8 : (v > 255 ? 255_u8 : v.to_u8)
    end

    # Computes filter parameters `{limit, blimit, thresh}` for a given loop filter level and sharpness.
    @[AlwaysInline]
    private def self.filter_params(lvl : Int32, sharpness : Int32) : {Int32, Int32, Int32}
      limit = lvl
      if sharpness > 0
        limit >>= (sharpness + 3) >> 2
        max_lim = 9 - sharpness
        limit = max_lim if limit > max_lim
      end
      limit = 1 if limit < 1
      blimit = 2 * (lvl + 2) + limit
      thresh = lvl >> 4
      {limit, blimit, thresh}
    end

    # Computes effective filter level for MI at `(r, c)` for plane `plane` and edge direction `dir` (0=V, 1=H).
    private def self.mi_filter_level(fb : FrameBuffer, fh : FullFrameHeader, r : Int32, c : Int32, plane : Int32, dir : Int32) : Int32
      idx = r * fb.mi_cols + c
      base_lvl = if plane == 0
                   fh.loop_filter_level[dir]
                 elsif plane == 1
                   fh.loop_filter_level[2]
                 else
                   fh.loop_filter_level[3]
                 end
      return 0 if base_lvl == 0

      if fh.delta_lf_present
        dlf_idx = if fh.delta_lf_multi
                    plane == 0 ? dir : (plane + 1)
                  else
                    0
                  end
        base_lvl = Constants.clamp(base_lvl + fb.mi_delta_lf[idx][dlf_idx].to_i32, 0, 63)
      end

      seg_id = fb.mi_seg_id[idx].to_i32
      if fh.segmentation_enabled
        feat = plane == 0 ? (dir == 0 ? SEG_LVL_ALT_LF_Y_V : SEG_LVL_ALT_LF_Y_H) : (plane == 1 ? SEG_LVL_ALT_LF_U : SEG_LVL_ALT_LF_V)
        if fh.feature_enabled[seg_id][feat]
          base_lvl = Constants.clamp(base_lvl + fh.feature_data[seg_id][feat], 0, 63)
        end
      end

      if fh.loop_filter_delta_enabled
        ref = fb.mi_ref0[idx].to_i32
        shift = base_lvl >> 5
        base_lvl += fh.loop_filter_ref_deltas[ref] << shift
        if ref > INTRA_FRAME
          mode = fb.mi_y_mode[idx].to_i32
          mode_type = (mode >= NEARESTMV && mode != GLOBALMV && mode != GLOBAL_GLOBALMV) ? 1 : 0
          base_lvl += fh.loop_filter_mode_deltas[mode_type] << shift
        end
        base_lvl = Constants.clamp(base_lvl, 0, 63)
      end

      base_lvl
    end

    # Narrow 4-tap filter (used for 4-wide edges or chroma or when not flat)
    @[AlwaysInline]
    private def self.filter4(p : Pointer(UInt8), step : Int32, blimit : Int32, limit : Int32, thresh : Int32) : Nil
      p1 = p[-2 * step].to_i32
      p0 = p[-1 * step].to_i32
      q0 = p[0 * step].to_i32
      q1 = p[1 * step].to_i32

      return if (p1 - p0).abs > limit || (q1 - q0).abs > limit || (p0 - q0).abs * 2 + ((p1 - q1).abs >> 1) > blimit

      hev = (p1 - p0).abs > thresh || (q1 - q0).abs > thresh
      f = clip_s8((hev ? 0 : clip_s8(p1 - q1)) + 3 * (q0 - p0))
      f1 = Math.min(f + 4, 127) >> 3
      f2 = Math.min(f + 3, 127) >> 3

      p[-1 * step] = clip_u8(p0 + f2)
      p[0 * step] = clip_u8(q0 - f1)
      unless hev
        f3 = (f1 + 1) >> 1
        p[-2 * step] = clip_u8(p1 + f3)
        p[1 * step] = clip_u8(q1 - f3)
      end
    end

    # 6-tap chroma filter (AV1 Spec Section 7.14.6.4)
    @[AlwaysInline]
    private def self.filter6(p : Pointer(UInt8), step : Int32, blimit : Int32, limit : Int32, thresh : Int32) : Nil
      p2 = p[-3 * step].to_i32
      p1 = p[-2 * step].to_i32
      p0 = p[-1 * step].to_i32
      q0 = p[0 * step].to_i32
      q1 = p[1 * step].to_i32
      q2 = p[2 * step].to_i32

      return if (p2 - p1).abs > limit || (p1 - p0).abs > limit || (q1 - q0).abs > limit || (q2 - q1).abs > limit ||
                (p0 - q0).abs * 2 + ((p1 - q1).abs >> 1) > blimit

      flat = (p1 - p0).abs <= 1 && (q1 - q0).abs <= 1 && (p2 - p0).abs <= 1 && (q2 - q0).abs <= 1
      if flat
        p[-2 * step] = ((p2 * 3 + p1 * 2 + p0 * 2 + q0 + 4) >> 3).to_u8
        p[-1 * step] = ((p2 + p1 * 2 + p0 * 2 + q0 * 2 + q1 + 4) >> 3).to_u8
        p[0 * step] = ((p1 + p0 * 2 + q0 * 2 + q1 * 2 + q2 + 4) >> 3).to_u8
        p[1 * step] = ((p0 + q0 * 2 + q1 * 2 + q2 * 3 + 4) >> 3).to_u8
      else
        filter4(p, step, blimit, limit, thresh)
      end
    end

    # 8-tap luma filter (AV1 Spec Section 7.14.6.4)
    @[AlwaysInline]
    private def self.filter8(p : Pointer(UInt8), step : Int32, blimit : Int32, limit : Int32, thresh : Int32) : Nil
      p3 = p[-4 * step].to_i32
      p2 = p[-3 * step].to_i32
      p1 = p[-2 * step].to_i32
      p0 = p[-1 * step].to_i32
      q0 = p[0 * step].to_i32
      q1 = p[1 * step].to_i32
      q2 = p[2 * step].to_i32
      q3 = p[3 * step].to_i32

      return if (p3 - p2).abs > limit || (p2 - p1).abs > limit || (p1 - p0).abs > limit ||
                (q1 - q0).abs > limit || (q2 - q1).abs > limit || (q3 - q2).abs > limit ||
                (p0 - q0).abs * 2 + ((p1 - q1).abs >> 1) > blimit

      flat = (p1 - p0).abs <= 1 && (q1 - q0).abs <= 1 &&
             (p2 - p0).abs <= 1 && (q2 - q0).abs <= 1 &&
             (p3 - p0).abs <= 1 && (q3 - q0).abs <= 1
      if flat
        p[-3 * step] = ((p3 * 3 + p2 * 2 + p1 + p0 + q0 + 4) >> 3).to_u8
        p[-2 * step] = ((p3 * 2 + p2 + p1 * 2 + p0 + q0 + q1 + 4) >> 3).to_u8
        p[-1 * step] = ((p3 + p2 + p1 + p0 * 2 + q0 + q1 + q2 + 4) >> 3).to_u8
        p[0 * step] = ((p2 + p1 + p0 + q0 * 2 + q1 + q2 + q3 + 4) >> 3).to_u8
        p[1 * step] = ((p1 + p0 + q0 + q1 * 2 + q2 + q3 * 2 + 4) >> 3).to_u8
        p[2 * step] = ((p0 + q0 + q1 + q2 * 2 + q3 * 3 + 4) >> 3).to_u8
      else
        filter4(p, step, blimit, limit, thresh)
      end
    end

    # 14-tap luma filter (AV1 Spec Section 7.14.6.4)
    @[AlwaysInline]
    private def self.filter14(p : Pointer(UInt8), step : Int32, blimit : Int32, limit : Int32, thresh : Int32) : Nil
      p3 = p[-4 * step].to_i32
      p2 = p[-3 * step].to_i32
      p1 = p[-2 * step].to_i32
      p0 = p[-1 * step].to_i32
      q0 = p[0 * step].to_i32
      q1 = p[1 * step].to_i32
      q2 = p[2 * step].to_i32
      q3 = p[3 * step].to_i32

      return if (p3 - p2).abs > limit || (p2 - p1).abs > limit || (p1 - p0).abs > limit ||
                (q1 - q0).abs > limit || (q2 - q1).abs > limit || (q3 - q2).abs > limit ||
                (p0 - q0).abs * 2 + ((p1 - q1).abs >> 1) > blimit

      flat = (p1 - p0).abs <= 1 && (q1 - q0).abs <= 1 &&
             (p2 - p0).abs <= 1 && (q2 - q0).abs <= 1 &&
             (p3 - p0).abs <= 1 && (q3 - q0).abs <= 1

      if flat
        p6 = p[-7 * step].to_i32
        p5 = p[-6 * step].to_i32
        p4 = p[-5 * step].to_i32
        q4 = p[4 * step].to_i32
        q5 = p[5 * step].to_i32
        q6 = p[6 * step].to_i32
        flat2 = (p4 - p0).abs <= 1 && (q4 - q0).abs <= 1 &&
                (p5 - p0).abs <= 1 && (q5 - q0).abs <= 1 &&
                (p6 - p0).abs <= 1 && (q6 - q0).abs <= 1
        if flat2
          p[-6 * step] = ((p6 * 7 + p5 * 2 + p4 + p3 + p2 + p1 + p0 + q0 + q1 + 8) >> 4).to_u8
          p[-5 * step] = ((p6 * 6 + p5 + p4 * 2 + p3 + p2 + p1 + p0 + q0 + q1 + q2 + 8) >> 4).to_u8
          p[-4 * step] = ((p6 * 5 + p5 + p4 + p3 * 2 + p2 + p1 + p0 + q0 + q1 + q2 + q3 + 8) >> 4).to_u8
          p[-3 * step] = ((p6 * 4 + p5 + p4 + p3 + p2 * 2 + p1 + p0 + q0 + q1 + q2 + q3 + q4 + 8) >> 4).to_u8
          p[-2 * step] = ((p6 * 3 + p5 + p4 + p3 + p2 + p1 * 2 + p0 + q0 + q1 + q2 + q3 + q4 + q5 + 8) >> 4).to_u8
          p[-1 * step] = ((p6 * 2 + p5 + p4 + p3 + p2 + p1 + p0 * 2 + q0 + q1 + q2 + q3 + q4 + q5 + q6 + 8) >> 4).to_u8
          p[0 * step] = ((p6 + p5 + p4 + p3 + p2 + p1 + p0 + q0 * 2 + q1 + q2 + q3 + q4 + q5 + q6 * 2 + 8) >> 4).to_u8
          p[1 * step] = ((p5 + p4 + p3 + p2 + p1 + p0 + q0 + q1 * 2 + q2 + q3 + q4 + q5 + q6 * 3 + 8) >> 4).to_u8
          p[2 * step] = ((p4 + p3 + p2 + p1 + p0 + q0 + q1 + q2 * 2 + q3 + q4 + q5 + q6 * 4 + 8) >> 4).to_u8
          p[3 * step] = ((p3 + p2 + p1 + p0 + q0 + q1 + q2 + q3 * 2 + q4 + q5 + q6 * 5 + 8) >> 4).to_u8
          p[4 * step] = ((p2 + p1 + p0 + q0 + q1 + q2 + q3 + q4 * 2 + q5 + q6 * 6 + 8) >> 4).to_u8
          p[5 * step] = ((p1 + p0 + q0 + q1 + q2 + q3 + q4 + q5 * 2 + q6 * 7 + 8) >> 4).to_u8
        else
          p[-3 * step] = ((p3 * 3 + p2 * 2 + p1 + p0 + q0 + 4) >> 3).to_u8
          p[-2 * step] = ((p3 * 2 + p2 + p1 * 2 + p0 + q0 + q1 + 4) >> 3).to_u8
          p[-1 * step] = ((p3 + p2 + p1 + p0 * 2 + q0 + q1 + q2 + 4) >> 3).to_u8
          p[0 * step] = ((p2 + p1 + p0 + q0 * 2 + q1 + q2 + q3 + 4) >> 3).to_u8
          p[1 * step] = ((p1 + p0 + q0 + q1 * 2 + q2 + q3 * 2 + 4) >> 3).to_u8
          p[2 * step] = ((p0 + q0 + q1 + q2 * 2 + q3 * 3 + 4) >> 3).to_u8
        end
      else
        filter4(p, step, blimit, limit, thresh)
      end
    end

    # Applies AV1 deblocking loop filter in-place to `fb`.
    def self.apply(fb : FrameBuffer, fh : FullFrameHeader) : Nil
      return if fh.coded_lossless || fh.allow_intrabc
      return if fh.loop_filter_level[0] == 0 && fh.loop_filter_level[1] == 0

      sharp = fh.loop_filter_sharpness
      y_ptr = fb.y_plane.to_unsafe
      u_ptr = fb.u_plane.to_unsafe
      v_ptr = fb.v_plane.to_unsafe

      # 1. Luma vertical edges (step = 1 across edge, iterate 4 rows per MI)
      if fh.loop_filter_level[0] > 0
        fb.mi_rows.times do |r|
          (1...fb.mi_cols).each do |c|
            filter_luma_edge(fb, fh, y_ptr, r, c, 0, sharp)
          end
        end
      end

      # 2. Luma horizontal edges (step = y_stride across edge, iterate 4 cols per MI)
      if fh.loop_filter_level[1] > 0
        (1...fb.mi_rows).each do |r|
          fb.mi_cols.times do |c|
            filter_luma_edge(fb, fh, y_ptr, r, c, 1, sharp)
          end
        end
      end

      # 3. Chroma U & V vertical and horizontal edges (on 4px chroma = 2 MI boundaries)
      { {1, u_ptr, fh.loop_filter_level[2]}, {2, v_ptr, fh.loop_filter_level[3]} }.each do |plane, ptr, base_lvl|
        next if base_lvl == 0
        # Vertical edges
        r = 0
        while r < fb.mi_rows
          c = 2
          while c < fb.mi_cols
            filter_chroma_edge(fb, fh, ptr, plane, r, c, 0, sharp)
            c += 2
          end
          r += 2
        end
        # Horizontal edges
        r = 2
        while r < fb.mi_rows
          c = 0
          while c < fb.mi_cols
            filter_chroma_edge(fb, fh, ptr, plane, r, c, 1, sharp)
            c += 2
          end
          r += 2
        end
      end
    end

    private def self.filter_luma_edge(
      fb : FrameBuffer,
      fh : FullFrameHeader,
      y_ptr : Pointer(UInt8),
      r : Int32,
      c : Int32,
      dir : Int32,
      sharp : Int32,
    ) : Nil
      idx_q = r * fb.mi_cols + c
      idx_p = dir == 0 ? (r * fb.mi_cols + (c - 1)) : ((r - 1) * fb.mi_cols + c)

      tx_q = fb.mi_tx_size[idx_q].to_i32
      tx_p = fb.mi_tx_size[idx_p].to_i32
      bsize_q = fb.mi_bsize[idx_q].to_i32
      bsize_p = fb.mi_bsize[idx_p].to_i32

      tx_dim_q = dir == 0 ? (TX_WIDTH[tx_q] >> 2) : (TX_HEIGHT[tx_q] >> 2)
      tx_dim_p = dir == 0 ? (TX_WIDTH[tx_p] >> 2) : (TX_HEIGHT[tx_p] >> 2)
      blk_dim_q = dir == 0 ? (1 << MI_WIDTH_LOG2[bsize_q]) : (1 << MI_HEIGHT_LOG2[bsize_q])

      coord = dir == 0 ? c : r
      is_blk_edge = (coord & (blk_dim_q - 1)) == 0
      is_tx_edge = (coord & (tx_dim_q - 1)) == 0
      return unless is_blk_edge || is_tx_edge

      # Skip interior edge if both sides are skipped inter blocks
      if fb.mi_skip[idx_q] != 0_u8 && fb.mi_skip[idx_p] != 0_u8 && fb.mi_is_inter[idx_q] != 0_u8 && fb.mi_is_inter[idx_p] != 0_u8 && !is_blk_edge
        return
      end

      lvl_q = mi_filter_level(fb, fh, r, c, 0, dir)
      lvl_p = dir == 0 ? mi_filter_level(fb, fh, r, c - 1, 0, dir) : mi_filter_level(fb, fh, r - 1, c, 0, dir)
      lvl = lvl_q > 0 ? lvl_q : lvl_p
      return if lvl == 0

      limit, blimit, thresh = filter_params(lvl, sharp)
      min_tx = Math.min(tx_dim_q, tx_dim_p) # in 4px units: 1 (4px), 2 (8px), >=4 (16+px)

      max_coord = dir == 0 ? fb.mi_cols : fb.mi_rows
      if min_tx >= 4 && (coord < 2 || coord + 2 > max_coord)
        min_tx = 2
      end
      stride = fb.y_stride
      if dir == 0
        # Vertical edge at x = c*4, y = r*4..r*4+3
        4.times do |dy|
          p = y_ptr + (r * 4 + dy) * stride + c * 4
          if min_tx >= 4
            filter14(p, 1, blimit, limit, thresh)
          elsif min_tx >= 2
            filter8(p, 1, blimit, limit, thresh)
          else
            filter4(p, 1, blimit, limit, thresh)
          end
        end
      else
        # Horizontal edge at y = r*4, x = c*4..c*4+3
        4.times do |dx|
          p = y_ptr + (r * 4) * stride + (c * 4 + dx)
          if min_tx >= 4
            filter14(p, stride, blimit, limit, thresh)
          elsif min_tx >= 2
            filter8(p, stride, blimit, limit, thresh)
          else
            filter4(p, stride, blimit, limit, thresh)
          end
        end
      end
    end

    private def self.filter_chroma_edge(
      fb : FrameBuffer,
      fh : FullFrameHeader,
      ptr : Pointer(UInt8),
      plane : Int32,
      r : Int32,
      c : Int32,
      dir : Int32,
      sharp : Int32,
    ) : Nil
      # Chroma MI is aligned to bottom-right of 2x2 MI block
      rq = Math.min(r | 1, fb.mi_rows - 1)
      cq = Math.min(c | 1, fb.mi_cols - 1)
      rp = dir == 0 ? rq : Math.min((r - 2) | 1, fb.mi_rows - 1)
      cp = dir == 0 ? Math.min((c - 2) | 1, fb.mi_cols - 1) : cq

      idx_q = rq * fb.mi_cols + cq
      idx_p = rp * fb.mi_cols + cp

      tx_q = fb.mi_uv_tx_size[idx_q].to_i32
      tx_p = fb.mi_uv_tx_size[idx_p].to_i32
      tx_dim_q = dir == 0 ? (TX_WIDTH[tx_q] >> 2) : (TX_HEIGHT[tx_q] >> 2)
      tx_dim_p = dir == 0 ? (TX_WIDTH[tx_p] >> 2) : (TX_HEIGHT[tx_p] >> 2)

      coord = (dir == 0 ? c : r) >> 1 # in 4px chroma units
      return unless (coord & (tx_dim_q - 1)) == 0

      if fb.mi_skip[idx_q] != 0_u8 && fb.mi_skip[idx_p] != 0_u8 && fb.mi_is_inter[idx_q] != 0_u8 && fb.mi_is_inter[idx_p] != 0_u8
        return
      end

      lvl_q = mi_filter_level(fb, fh, rq, cq, plane, dir)
      lvl_p = mi_filter_level(fb, fh, rp, cp, plane, dir)
      lvl = lvl_q > 0 ? lvl_q : lvl_p
      return if lvl == 0

      limit, blimit, thresh = filter_params(lvl, sharp)
      min_tx = Math.min(tx_dim_q, tx_dim_p)
      stride = fb.uv_stride
      if dir == 0
        4.times do |dy|
          p = ptr + (r * 2 + dy) * stride + c * 2
          if min_tx >= 2
            filter6(p, 1, blimit, limit, thresh)
          else
            filter4(p, 1, blimit, limit, thresh)
          end
        end
      else
        4.times do |dx|
          p = ptr + (r * 2) * stride + (c * 2 + dx)
          if min_tx >= 2
            filter6(p, stride, blimit, limit, thresh)
          else
            filter4(p, stride, blimit, limit, thresh)
          end
        end
      end
    end
  end
end
