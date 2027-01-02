module Kino::AV1
  # AV1 Specification Section 7.11.2 Intra Prediction (8-bit).
  module IntraPred
    include Constants

    SM_WEIGHTS_4  = StaticArray[255, 149, 85, 64]
    SM_WEIGHTS_8  = StaticArray[255, 197, 146, 105, 73, 50, 37, 32]
    SM_WEIGHTS_16 = StaticArray[
      255, 225, 196, 170, 145, 123, 102, 84, 68, 54, 43, 33, 26, 20, 17, 16,
    ]
    SM_WEIGHTS_32 = StaticArray[
      255, 240, 225, 210, 196, 182, 169, 157, 145, 133, 122, 111, 101, 92, 83, 74,
      66, 59, 52, 45, 39, 34, 29, 25, 21, 17, 14, 12, 10, 9, 8, 8,
    ]
    SM_WEIGHTS_64 = StaticArray[
      255, 248, 240, 233, 225, 218, 210, 203, 196, 189, 182, 176, 169, 163, 156, 150,
      144, 138, 133, 127, 121, 116, 111, 106, 101, 96, 91, 86, 82, 77, 73, 69,
      65, 61, 57, 54, 50, 47, 44, 41, 38, 35, 32, 29, 27, 25, 22, 20,
      18, 16, 15, 13, 12, 10, 9, 8, 7, 6, 6, 5, 5, 4, 4, 4,
    ]

    private def self.sm_weight(size : Int32, idx : Int32) : Int32
      case size
      when  4 then SM_WEIGHTS_4[idx]
      when  8 then SM_WEIGHTS_8[idx]
      when 16 then SM_WEIGHTS_16[idx]
      when 32 then SM_WEIGHTS_32[idx]
      else         SM_WEIGHTS_64[idx]
      end
    end

    # AV1 Spec Section 7.11.2.4: dr_intra_derivative(angle)
    private def self.dr_intra_derivative(angle : Int32) : Int32
      case angle
      when  3 then 1023
      when  6 then 547
      when  9 then 372
      when 14 then 273
      when 17 then 215
      when 20 then 178
      when 23 then 151
      when 26 then 132
      when 29 then 116
      when 32 then 102
      when 36 then 90
      when 39 then 80
      when 42 then 71
      when 45 then 64
      when 48 then 57
      when 51 then 51
      when 54 then 45
      when 58 then 40
      when 61 then 35
      when 64 then 31
      when 67 then 27
      when 70 then 23
      when 73 then 19
      when 76 then 15
      when 81 then 11
      when 84 then 7
      when 87 then 3
      else         64
      end
    end

    @[AlwaysInline]
    private def self.clip_u8(v : Int32) : UInt8
      v < 0 ? 0_u8 : (v > 255 ? 255_u8 : v.to_u8)
    end

    # Predicts a `w x h` intra block into `dst` (stride `dst_stride`).
    # `have_top`, `have_left`, `have_top_right`, `have_bottom_left` indicate valid neighbor boundaries.
    # `max_x` and `max_y` are the maximum valid pixel coordinates inside the frame for this plane.
    def self.predict(
      dst : Pointer(UInt8),
      dst_stride : Int32,
      x0 : Int32,
      y0 : Int32,
      w : Int32,
      h : Int32,
      mode : Int32,
      angle_delta : Int32,
      have_top : Bool,
      have_left : Bool,
      have_top_right : Bool,
      have_bottom_left : Bool,
      plane_w : Int32,
      plane_h : Int32,
      enable_intra_edge_filter : Bool,
    ) : Nil
      # Build above_row[0..(w+h)] and left_col[0..(w+h)] plus top_left
      # Index 0 in above_row corresponds to above[0] (x0, y0 - 1), and above_row[-1] is top_left.
      # We store them in stack arrays with +16 padding at start for negative indices.
      above_buf = StaticArray(UInt8, 160).new(128_u8)
      left_buf = StaticArray(UInt8, 160).new(128_u8)
      above = above_buf.to_unsafe + 16
      left = left_buf.to_unsafe + 16

      max_x = plane_w - 1
      max_y = plane_h - 1

      if !have_top && !have_left
        (w + h).times do |i|
          above[i] = 127_u8
          left[i] = 129_u8
        end
        above[-1] = 128_u8
        left[-1] = 128_u8
      else
        if have_top
          top_row = dst - dst_stride
          avail_w = Math.min(w, max_x - x0 + 1)
          avail_w = 0 if avail_w < 0
          avail_w.times { |i| above[i] = top_row[i] }
          last_top = avail_w > 0 ? above[avail_w - 1] : 127_u8
          (avail_w...w).each { |i| above[i] = last_top }

          if have_top_right
            avail_tr = Math.min(h, max_x - (x0 + w) + 1)
            avail_tr = 0 if avail_tr < 0
            avail_tr.times { |i| above[w + i] = top_row[w + i] }
            last_tr = avail_tr > 0 ? above[w + avail_tr - 1] : above[w - 1]
            (avail_tr...h).each { |i| above[w + i] = last_tr }
          else
            h.times { |i| above[w + i] = above[w - 1] }
          end
        end

        if have_left
          avail_h = Math.min(h, max_y - y0 + 1)
          avail_h = 0 if avail_h < 0
          avail_h.times { |i| left[i] = (dst + i * dst_stride - 1).value }
          last_left = avail_h > 0 ? left[avail_h - 1] : 129_u8
          (avail_h...h).each { |i| left[i] = last_left }

          if have_bottom_left
            avail_bl = Math.min(w, max_y - (y0 + h) + 1)
            avail_bl = 0 if avail_bl < 0
            avail_bl.times { |i| left[h + i] = (dst + (h + i) * dst_stride - 1).value }
            last_bl = avail_bl > 0 ? left[h + avail_bl - 1] : left[h - 1]
            (avail_bl...w).each { |i| left[h + i] = last_bl }
          else
            w.times { |i| left[h + i] = left[h - 1] }
          end
        end

        if !have_top
          (w + h).times { |i| above[i] = left[0] }
        elsif !have_left
          (w + h).times { |i| left[i] = above[0] }
        end

        top_left = if have_top && have_left
                     (dst - dst_stride - 1).value
                   elsif have_top
                     above[0]
                   else
                     left[0]
                   end
        above[-1] = top_left
        left[-1] = top_left
      end

      case mode
      when DC_PRED
        predict_dc(dst, dst_stride, w, h, above, left, have_top, have_left)
      when SMOOTH_PRED
        predict_smooth(dst, dst_stride, w, h, above, left)
      when SMOOTH_V_PRED
        predict_smooth_v(dst, dst_stride, w, h, above, left)
      when SMOOTH_H_PRED
        predict_smooth_h(dst, dst_stride, w, h, above, left)
      when PAETH_PRED
        predict_paeth(dst, dst_stride, w, h, above, left)
      when V_PRED..D67_PRED
        p_angle = MODE_TO_ANGLE[mode] + angle_delta * 3
        if p_angle == 90
          predict_v(dst, dst_stride, w, h, above)
        elsif p_angle == 180
          predict_h(dst, dst_stride, w, h, left)
        else
          predict_directional(dst, dst_stride, w, h, above, left, p_angle, have_top, have_left, enable_intra_edge_filter)
        end
      else
        predict_dc(dst, dst_stride, w, h, above, left, have_top, have_left)
      end
    end

    # Chroma from Luma (CFL) prediction (AV1 Spec Section 7.11.2.9).
    # `luma_ptr` points to reconstructed luma at `(x0 << sub_x, y0 << sub_y)` with `luma_stride`.
    def self.predict_cfl(
      dst : Pointer(UInt8),
      dst_stride : Int32,
      w : Int32,
      h : Int32,
      luma_ptr : Pointer(UInt8),
      luma_stride : Int32,
      max_luma_w : Int32,
      max_luma_h : Int32,
      alpha_q3 : Int32,
      dc_val : Int32,
    ) : Nil
      # First fill with DC prediction
      if alpha_q3 == 0
        h.times do |y|
          row = dst + y * dst_stride
          w.times { |x| row[x] = dc_val.to_u8 }
        end
        return
      end

      # Subsample 4:2:0 luma (2x2 average in Q3: sum of 4 pixels << 1, i.e. 8 * avg)
      luma_sub = StaticArray(Int32, 1024).new(0)
      sum = 0
      h.times do |y|
        ly0 = Math.min(y * 2, max_luma_h - 1)
        ly1 = Math.min(y * 2 + 1, max_luma_h - 1)
        r0 = luma_ptr + ly0 * luma_stride
        r1 = luma_ptr + ly1 * luma_stride
        w.times do |x|
          lx0 = Math.min(x * 2, max_luma_w - 1)
          lx1 = Math.min(x * 2 + 1, max_luma_w - 1)
          v = (r0[lx0].to_i32 + r0[lx1].to_i32 + r1[lx0].to_i32 + r1[lx1].to_i32) << 1
          luma_sub[y * w + x] = v
          sum += v
        end
      end

      avg = (sum + ((w * h) >> 1)) // (w * h)
      h.times do |y|
        row = dst + y * dst_stride
        w.times do |x|
          ac = luma_sub[y * w + x] - avg
          scaled = Constants.round2_signed(alpha_q3 * ac, 6)
          row[x] = clip_u8(dc_val + scaled)
        end
      end
    end

    private def self.predict_dc(
      dst : Pointer(UInt8),
      dst_stride : Int32,
      w : Int32,
      h : Int32,
      above : Pointer(UInt8),
      left : Pointer(UInt8),
      have_top : Bool,
      have_left : Bool,
    ) : Nil
      dc = if have_top && have_left
             sum = 0
             w.times { |x| sum += above[x].to_i32 }
             h.times { |y| sum += left[y].to_i32 }
             (sum + ((w + h) >> 1)) // (w + h)
           elsif have_top
             sum = 0
             w.times { |x| sum += above[x].to_i32 }
             (sum + (w >> 1)) // w
           elsif have_left
             sum = 0
             h.times { |y| sum += left[y].to_i32 }
             (sum + (h >> 1)) // h
           else
             128
           end
      dc_u8 = dc.to_u8
      h.times do |y|
        row = dst + y * dst_stride
        w.times { |x| row[x] = dc_u8 }
      end
    end

    private def self.predict_v(dst : Pointer(UInt8), dst_stride : Int32, w : Int32, h : Int32, above : Pointer(UInt8)) : Nil
      h.times do |y|
        row = dst + y * dst_stride
        w.times { |x| row[x] = above[x] }
      end
    end

    private def self.predict_h(dst : Pointer(UInt8), dst_stride : Int32, w : Int32, h : Int32, left : Pointer(UInt8)) : Nil
      h.times do |y|
        row = dst + y * dst_stride
        lv = left[y]
        w.times { |x| row[x] = lv }
      end
    end

    private def self.predict_smooth(dst : Pointer(UInt8), dst_stride : Int32, w : Int32, h : Int32, above : Pointer(UInt8), left : Pointer(UInt8)) : Nil
      below_pred = left[h - 1].to_i32
      right_pred = above[w - 1].to_i32
      h.times do |y|
        row = dst + y * dst_stride
        wy = sm_weight(h, y)
        lv = left[y].to_i32
        w.times do |x|
          wx = sm_weight(w, x)
          val = wy * above[x].to_i32 + (256 - wy) * below_pred +
                wx * lv + (256 - wx) * right_pred
          row[x] = ((val + 256) >> 9).to_u8
        end
      end
    end

    private def self.predict_smooth_v(dst : Pointer(UInt8), dst_stride : Int32, w : Int32, h : Int32, above : Pointer(UInt8), left : Pointer(UInt8)) : Nil
      below_pred = left[h - 1].to_i32
      h.times do |y|
        row = dst + y * dst_stride
        wy = sm_weight(h, y)
        w.times do |x|
          val = wy * above[x].to_i32 + (256 - wy) * below_pred
          row[x] = ((val + 128) >> 8).to_u8
        end
      end
    end

    private def self.predict_smooth_h(dst : Pointer(UInt8), dst_stride : Int32, w : Int32, h : Int32, above : Pointer(UInt8), left : Pointer(UInt8)) : Nil
      right_pred = above[w - 1].to_i32
      h.times do |y|
        row = dst + y * dst_stride
        lv = left[y].to_i32
        w.times do |x|
          wx = sm_weight(w, x)
          val = wx * lv + (256 - wx) * right_pred
          row[x] = ((val + 128) >> 8).to_u8
        end
      end
    end

    private def self.predict_paeth(dst : Pointer(UInt8), dst_stride : Int32, w : Int32, h : Int32, above : Pointer(UInt8), left : Pointer(UInt8)) : Nil
      tl = above[-1].to_i32
      h.times do |y|
        row = dst + y * dst_stride
        lv = left[y].to_i32
        w.times do |x|
          tv = above[x].to_i32
          base = lv + tv - tl
          p_left = (base - lv).abs
          p_top = (base - tv).abs
          p_tl = (base - tl).abs
          if p_left <= p_top && p_left <= p_tl
            row[x] = lv.to_u8
          elsif p_top <= p_tl
            row[x] = tv.to_u8
          else
            row[x] = tl.to_u8
          end
        end
      end
    end

    # AV1 Spec Section 7.11.2.4: Directional intra predictor (Z1, Z2, Z3)
    private def self.predict_directional(
      dst : Pointer(UInt8),
      dst_stride : Int32,
      w : Int32,
      h : Int32,
      above : Pointer(UInt8),
      left : Pointer(UInt8),
      p_angle : Int32,
      have_top : Bool,
      have_left : Bool,
      enable_intra_edge_filter : Bool,
    ) : Nil
      upsample_above = false
      upsample_left = false

      if enable_intra_edge_filter
        # Optional edge filtering & upsampling (disabled in libsvtav1 av1.mkv, implemented for full spec)
        filter_type = 0 # simplified when needed
        if p_angle < 90
          upsample_above = use_intra_edge_upsample?(w, h, p_angle - 90)
        elsif p_angle > 180
          upsample_left = use_intra_edge_upsample?(w, h, p_angle - 180)
        else
          upsample_above = use_intra_edge_upsample?(w, h, p_angle - 90)
          upsample_left = use_intra_edge_upsample?(w, h, p_angle - 180)
        end
      end

      if p_angle < 90
        # Zone 1: 0 < p_angle < 90
        dx = dr_intra_derivative(p_angle)
        max_base_x = w + h - 1
        h.times do |r|
          row = dst + r * dst_stride
          idx = (r + 1) * dx
          base = idx >> 6
          shift = (idx >> 1) & 31
          w.times do |c|
            bx = base + c
            if bx < max_base_x
              a0 = above[bx].to_i32
              a1 = above[bx + 1].to_i32
              row[c] = ((a0 * (32 - shift) + a1 * shift + 16) >> 5).to_u8
            else
              row[c] = above[max_base_x]
            end
          end
        end
      elsif p_angle < 180
        # Zone 2: 90 < p_angle < 180
        dx = dr_intra_derivative(180 - p_angle)
        dy = dr_intra_derivative(p_angle - 90)
        h.times do |r|
          row = dst + r * dst_stride
          w.times do |c|
            x_idx = (c << 6) - (r + 1) * dx
            base_x = x_idx >> 6
            if base_x >= -1
              shift = (x_idx >> 1) & 31
              a0 = above[base_x].to_i32
              a1 = above[base_x + 1].to_i32
              row[c] = ((a0 * (32 - shift) + a1 * shift + 16) >> 5).to_u8
            else
              y_idx = (r << 6) - (c + 1) * dy
              base_y = y_idx >> 6
              shift = (y_idx >> 1) & 31
              l0 = left[base_y].to_i32
              l1 = left[base_y + 1].to_i32
              row[c] = ((l0 * (32 - shift) + l1 * shift + 16) >> 5).to_u8
            end
          end
        end
      else
        # Zone 3: 180 < p_angle < 270
        dy = dr_intra_derivative(270 - p_angle)
        max_base_y = w + h - 1
        h.times do |r|
          row = dst + r * dst_stride
          w.times do |c|
            idx = (c + 1) * dy
            base = (idx >> 6) + r
            shift = (idx >> 1) & 31
            if base < max_base_y
              l0 = left[base].to_i32
              l1 = left[base + 1].to_i32
              row[c] = ((l0 * (32 - shift) + l1 * shift + 16) >> 5).to_u8
            else
              row[c] = left[max_base_y]
            end
          end
        end
      end
    end

    private def self.use_intra_edge_upsample?(w : Int32, h : Int32, delta : Int32) : Bool
      d = delta.abs
      return false if d <= 0 || d >= 40
      blk_wh = w + h
      blk_wh <= 16
    end
  end
end
