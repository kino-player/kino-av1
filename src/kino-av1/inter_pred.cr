module Kino::AV1
  # AV1 Specification Section 7.11.3 Inter Prediction (8-bit 4:2:0).
  # Implements 8-tap & 4-tap subpixel interpolation, single & compound prediction, and OBMC.
  module InterPred
    include Constants

    # 8-tap subpixel filters (16 phases x 8 taps, sum = 128) — AV1 Spec Section 7.11.3.4
    SUBPEL_FILTERS_REGULAR = StaticArray[
      StaticArray[0, 0, 0, 128, 0, 0, 0, 0],
      StaticArray[0, 2, -6, 126, 8, -2, 0, 0],
      StaticArray[0, 2, -10, 122, 18, -4, 0, 0],
      StaticArray[0, 2, -12, 116, 28, -8, 2, 0],
      StaticArray[0, 2, -14, 110, 38, -10, 2, 0],
      StaticArray[0, 2, -14, 102, 48, -12, 2, 0],
      StaticArray[0, 2, -16, 94, 58, -12, 2, 0],
      StaticArray[0, 2, -14, 84, 66, -12, 2, 0],
      StaticArray[0, 2, -14, 76, 76, -14, 2, 0],
      StaticArray[0, 2, -12, 66, 84, -14, 2, 0],
      StaticArray[0, 2, -12, 58, 94, -16, 2, 0],
      StaticArray[0, 2, -12, 48, 102, -14, 2, 0],
      StaticArray[0, 2, -10, 38, 110, -14, 2, 0],
      StaticArray[0, 2, -8, 28, 116, -12, 2, 0],
      StaticArray[0, 0, -4, 18, 122, -10, 2, 0],
      StaticArray[0, 0, -2, 8, 126, -6, 2, 0],
    ]

    SUBPEL_FILTERS_SMOOTH = StaticArray[
      StaticArray[0, 0, 0, 128, 0, 0, 0, 0],
      StaticArray[0, 2, 28, 62, 34, 2, 0, 0],
      StaticArray[0, 0, 26, 62, 36, 4, 0, 0],
      StaticArray[0, 0, 22, 62, 40, 4, 0, 0],
      StaticArray[0, 0, 20, 60, 42, 6, 0, 0],
      StaticArray[0, 0, 18, 58, 44, 8, 0, 0],
      StaticArray[0, 0, 16, 56, 46, 10, 0, 0],
      StaticArray[0, -2, 16, 54, 48, 12, 0, 0],
      StaticArray[0, -2, 14, 52, 52, 14, -2, 0],
      StaticArray[0, 0, 12, 48, 54, 16, -2, 0],
      StaticArray[0, 0, 10, 46, 56, 16, 0, 0],
      StaticArray[0, 0, 8, 44, 58, 18, 0, 0],
      StaticArray[0, 0, 6, 42, 60, 20, 0, 0],
      StaticArray[0, 0, 4, 40, 62, 22, 0, 0],
      StaticArray[0, 0, 4, 36, 62, 26, 0, 0],
      StaticArray[0, 0, 2, 34, 62, 28, 2, 0],
    ]

    SUBPEL_FILTERS_SHARP = StaticArray[
      StaticArray[0, 0, 0, 128, 0, 0, 0, 0],
      StaticArray[-2, 2, -6, 126, 8, -2, 2, 0],
      StaticArray[-2, 6, -12, 124, 16, -6, 4, -2],
      StaticArray[-2, 8, -18, 120, 26, -10, 6, -2],
      StaticArray[-4, 10, -22, 116, 38, -14, 6, -2],
      StaticArray[-4, 10, -22, 108, 48, -18, 8, -2],
      StaticArray[-4, 10, -24, 100, 60, -20, 8, -2],
      StaticArray[-4, 10, -24, 90, 70, -22, 10, -2],
      StaticArray[-4, 12, -24, 80, 80, -24, 12, -4],
      StaticArray[-2, 10, -22, 70, 90, -24, 10, -4],
      StaticArray[-2, 8, -20, 60, 100, -24, 10, -4],
      StaticArray[-2, 8, -18, 48, 108, -22, 10, -4],
      StaticArray[-2, 6, -14, 38, 116, -22, 10, -4],
      StaticArray[-2, 6, -10, 26, 120, -18, 8, -2],
      StaticArray[-2, 4, -6, 16, 124, -12, 6, -2],
      StaticArray[0, 2, -2, 8, 126, -6, 2, -2],
    ]

    # 4-tap filters for width/height <= 4 (stored in 8-tap format, taps at indices 2..5)
    SUBPEL_FILTERS_4TAP_REGULAR = StaticArray[
      StaticArray[0, 0, 0, 128, 0, 0, 0, 0],
      StaticArray[0, 0, -4, 126, 8, -2, 0, 0],
      StaticArray[0, 0, -8, 122, 18, -4, 0, 0],
      StaticArray[0, 0, -10, 116, 28, -6, 0, 0],
      StaticArray[0, 0, -12, 110, 38, -8, 0, 0],
      StaticArray[0, 0, -12, 102, 48, -10, 0, 0],
      StaticArray[0, 0, -14, 94, 58, -10, 0, 0],
      StaticArray[0, 0, -12, 84, 66, -10, 0, 0],
      StaticArray[0, 0, -12, 76, 76, -12, 0, 0],
      StaticArray[0, 0, -10, 66, 84, -12, 0, 0],
      StaticArray[0, 0, -10, 58, 94, -14, 0, 0],
      StaticArray[0, 0, -10, 48, 102, -12, 0, 0],
      StaticArray[0, 0, -8, 38, 110, -12, 0, 0],
      StaticArray[0, 0, -6, 28, 116, -10, 0, 0],
      StaticArray[0, 0, -4, 18, 122, -8, 0, 0],
      StaticArray[0, 0, -2, 8, 126, -4, 0, 0],
    ]

    SUBPEL_FILTERS_4TAP_SMOOTH = StaticArray[
      StaticArray[0, 0, 0, 128, 0, 0, 0, 0],
      StaticArray[0, 0, 30, 62, 34, 2, 0, 0],
      StaticArray[0, 0, 26, 62, 36, 4, 0, 0],
      StaticArray[0, 0, 22, 62, 40, 4, 0, 0],
      StaticArray[0, 0, 20, 60, 42, 6, 0, 0],
      StaticArray[0, 0, 18, 58, 44, 8, 0, 0],
      StaticArray[0, 0, 16, 56, 46, 10, 0, 0],
      StaticArray[0, 0, 14, 54, 48, 12, 0, 0],
      StaticArray[0, 0, 12, 52, 52, 12, 0, 0],
      StaticArray[0, 0, 12, 48, 54, 14, 0, 0],
      StaticArray[0, 0, 10, 46, 56, 16, 0, 0],
      StaticArray[0, 0, 8, 44, 58, 18, 0, 0],
      StaticArray[0, 0, 6, 42, 60, 20, 0, 0],
      StaticArray[0, 0, 4, 40, 62, 22, 0, 0],
      StaticArray[0, 0, 4, 36, 62, 26, 0, 0],
      StaticArray[0, 0, 2, 34, 62, 30, 0, 0],
    ]

    # OBMC masks (AV1 Spec Section 7.11.3.9)
    OBMC_MASK_2  = StaticArray[45, 64]
    OBMC_MASK_4  = StaticArray[39, 50, 59, 64]
    OBMC_MASK_8  = StaticArray[36, 42, 48, 53, 57, 61, 64, 64]
    OBMC_MASK_16 = StaticArray[34, 37, 40, 43, 46, 49, 52, 54, 56, 58, 60, 61, 64, 64, 64, 64]
    OBMC_MASK_32 = StaticArray[
      33, 35, 36, 38, 40, 41, 43, 44, 45, 47, 48, 50, 51, 52, 53, 55,
      56, 57, 58, 59, 60, 60, 61, 62, 64, 64, 64, 64, 64, 64, 64, 64,
    ]

    def self.obmc_mask(len : Int32, idx : Int32) : Int32
      case len
      when  2 then OBMC_MASK_2[idx]
      when  4 then OBMC_MASK_4[idx]
      when  8 then OBMC_MASK_8[idx]
      when 16 then OBMC_MASK_16[idx]
      else         OBMC_MASK_32[idx]
      end
    end

    @[AlwaysInline]
    private def self.clip_u8(v : Int32) : UInt8
      v < 0 ? 0_u8 : (v > 255 ? 255_u8 : v.to_u8)
    end

    @[AlwaysInline]
    private def self.get_filter(filter_type : Int32, phase : Int32, is_4tap : Bool) : StaticArray(Int32, 8)
      case filter_type
      when EIGHTTAP_SMOOTH
        is_4tap ? SUBPEL_FILTERS_4TAP_SMOOTH[phase] : SUBPEL_FILTERS_SMOOTH[phase]
      when EIGHTTAP_SHARP
        is_4tap ? SUBPEL_FILTERS_4TAP_REGULAR[phase] : SUBPEL_FILTERS_SHARP[phase]
      when BILINEAR
        p = phase * 8
        StaticArray[0, 0, 0, 128 - p, p, 0, 0, 0]
      else
        is_4tap ? SUBPEL_FILTERS_4TAP_REGULAR[phase] : SUBPEL_FILTERS_REGULAR[phase]
      end
    end

    # Computes raw 14-bit convolved prediction (AV1 Spec Section 7.11.3.4) into `out_buf` (Int16, stride = bw).
    # `mv_row`, `mv_col` are in 1/8 luma pixel units.
    # For plane 0 (luma): subpel is `mv << 1` (1/16 pel).
    # For plane 1/2 (4:2:0 chroma): subpel is `mv` (1/16 chroma pel).
    def self.convolve_2d_raw(
      ref_plane : Bytes,
      ref_stride : Int32,
      ref_w : Int32,
      ref_h : Int32,
      x0 : Int32,
      y0 : Int32,
      bw : Int32,
      bh : Int32,
      mv_row : Int32,
      mv_col : Int32,
      plane : Int32,
      filter_h : Int32,
      filter_v : Int32,
      out_buf : Pointer(Int16),
      horiz_tmp : Pointer(Int32),
    ) : Nil
      # Subpixel position in 1/16 pel units (AV1 Spec: mv is 1/8 luma = 1/16 chroma for 4:2:0)
      sub_x = plane == 0 ? (mv_col << 1) : mv_col
      sub_y = plane == 0 ? (mv_row << 1) : mv_row

      int_x = x0 + (sub_x >> 4)
      int_y = y0 + (sub_y >> 4)
      frac_x = sub_x & 15
      frac_y = sub_y & 15

      ref_ptr = ref_plane.to_unsafe
      max_x = ref_w - 1
      max_y = ref_h - 1

      if frac_x == 0 && frac_y == 0
        # Fast path: integer pel copy (shifted to 14-bit: val << 4, wait: round_bits = 11 -> single shift is 3 + 7 = 10 -> 14-bit has +4 fractional bits)
        # In AV1 Spec Section 7.11.3.4:
        #   horiz: round2(sum, 3) -> 8 + 7 - 3 = 12 bits (4 frac bits)
        #   vert:  round2(sum, 7) -> 12 + 7 - 7 = 12 bits (4 frac bits, range ~0..4096)
        #   final single: round2(v, 4) -> 8 bits
        #   final compound avg: round2(v0 + v1, 5) -> 8 bits!
        bh.times do |y|
          sy = Constants.clamp(int_y + y, 0, max_y)
          srow = ref_ptr + sy * ref_stride
          drow = out_buf + y * bw
          bw.times do |x|
            sx = Constants.clamp(int_x + x, 0, max_x)
            drow[x] = (srow[sx].to_i32 << 4).to_i16
          end
        end
        return
      end

      fh = get_filter(filter_h, frac_x, bw <= 4)
      fv = get_filter(filter_v, frac_y, bh <= 4)

      if frac_y == 0
        # Horizontal-only filter
        bh.times do |y|
          sy = Constants.clamp(int_y + y, 0, max_y)
          srow = ref_ptr + sy * ref_stride
          drow = out_buf + y * bw
          bw.times do |x|
            sum = 0
            8.times do |t|
              sx = Constants.clamp(int_x + x + t - 3, 0, max_x)
              sum += srow[sx].to_i32 * fh[t]
            end
            drow[x] = ((sum + 4) >> 3).to_i16
          end
        end
        return
      end

      if frac_x == 0
        # Vertical-only filter
        bh.times do |y|
          drow = out_buf + y * bw
          bw.times do |x|
            sx = Constants.clamp(int_x + x, 0, max_x)
            sum = 0
            8.times do |t|
              sy = Constants.clamp(int_y + y + t - 3, 0, max_y)
              sum += ref_ptr[sy * ref_stride + sx].to_i32 * fv[t]
            end
            drow[x] = ((sum + 4) >> 3).to_i16
          end
        end
        return
      end

      # Full 2D separable 8-tap filter
      # Step 1: Horizontal filter on (bh + 7) rows
      tmp_h = bh + 7
      tmp_h.times do |y|
        sy = Constants.clamp(int_y + y - 3, 0, max_y)
        srow = ref_ptr + sy * ref_stride
        trow = horiz_tmp + y * bw
        bw.times do |x|
          sum = 0
          8.times do |t|
            sx = Constants.clamp(int_x + x + t - 3, 0, max_x)
            sum += srow[sx].to_i32 * fh[t]
          end
          trow[x] = (sum + 4) >> 3
        end
      end

      # Step 2: Vertical filter on bh rows
      bh.times do |y|
        drow = out_buf + y * bw
        bw.times do |x|
          sum = 0
          8.times do |t|
            sum += horiz_tmp[(y + t) * bw + x] * fv[t]
          end
          drow[x] = ((sum + 64) >> 7).to_i16
        end
      end
    end

    # Single-reference inter prediction directly into `dst` (8-bit pixels).
    def self.predict_single(
      ref_plane : Bytes,
      ref_stride : Int32,
      ref_w : Int32,
      ref_h : Int32,
      dst : Pointer(UInt8),
      dst_stride : Int32,
      x0 : Int32,
      y0 : Int32,
      bw : Int32,
      bh : Int32,
      mv_row : Int32,
      mv_col : Int32,
      plane : Int32,
      filter_h : Int32,
      filter_v : Int32,
      buf0 : Pointer(Int16),
      horiz_tmp : Pointer(Int32),
    ) : Nil
      convolve_2d_raw(ref_plane, ref_stride, ref_w, ref_h, x0, y0, bw, bh, mv_row, mv_col, plane, filter_h, filter_v, buf0, horiz_tmp)
      bh.times do |y|
        drow = dst + y * dst_stride
        srow = buf0 + y * bw
        bw.times do |x|
          drow[x] = clip_u8((srow[x].to_i32 + 8) >> 4)
        end
      end
    end

    # Compound-reference inter prediction (average or distance-weighted) into `dst`.
    def self.predict_compound(
      ref0_plane : Bytes,
      ref0_stride : Int32,
      ref0_w : Int32,
      ref0_h : Int32,
      ref1_plane : Bytes,
      ref1_stride : Int32,
      ref1_w : Int32,
      ref1_h : Int32,
      dst : Pointer(UInt8),
      dst_stride : Int32,
      x0 : Int32,
      y0 : Int32,
      bw : Int32,
      bh : Int32,
      mv0_row : Int32,
      mv0_col : Int32,
      mv1_row : Int32,
      mv1_col : Int32,
      plane : Int32,
      filter_h : Int32,
      filter_v : Int32,
      w0 : Int32,
      w1 : Int32,
      buf0 : Pointer(Int16),
      buf1 : Pointer(Int16),
      horiz_tmp : Pointer(Int32),
    ) : Nil
      convolve_2d_raw(ref0_plane, ref0_stride, ref0_w, ref0_h, x0, y0, bw, bh, mv0_row, mv0_col, plane, filter_h, filter_v, buf0, horiz_tmp)
      convolve_2d_raw(ref1_plane, ref1_stride, ref1_w, ref1_h, x0, y0, bw, bh, mv1_row, mv1_col, plane, filter_h, filter_v, buf1, horiz_tmp)

      if w0 == w1
        # Equal-weight compound average
        bh.times do |y|
          drow = dst + y * dst_stride
          s0 = buf0 + y * bw
          s1 = buf1 + y * bw
          bw.times do |x|
            drow[x] = clip_u8((s0[x].to_i32 + s1[x].to_i32 + 16) >> 5)
          end
        end
      else
        # Distance-weighted compound (w0 + w1 == 16)
        bh.times do |y|
          drow = dst + y * dst_stride
          s0 = buf0 + y * bw
          s1 = buf1 + y * bw
          bw.times do |x|
            v = w0 * s0[x].to_i32 + w1 * s1[x].to_i32
            drow[x] = clip_u8((v + 128) >> 8)
          end
        end
      end
    end

    # Blends OBMC above strip (`rows` rows, `w` cols) into `dst`.
    def self.blend_obmc_above(
      dst : Pointer(UInt8),
      dst_stride : Int32,
      above_pred : Pointer(Int16),
      w : Int32,
      rows : Int32,
    ) : Nil
      rows.times do |y|
        m = obmc_mask(rows, y)
        drow = dst + y * dst_stride
        arow = above_pred + y * w
        w.times do |x|
          a = clip_u8((arow[x].to_i32 + 8) >> 4).to_i32
          drow[x] = ((m * drow[x].to_i32 + (64 - m) * a + 32) >> 6).to_u8
        end
      end
    end

    # Blends OBMC left strip (`h` rows, `cols` cols) into `dst`.
    def self.blend_obmc_left(
      dst : Pointer(UInt8),
      dst_stride : Int32,
      left_pred : Pointer(Int16),
      cols : Int32,
      h : Int32,
    ) : Nil
      h.times do |y|
        drow = dst + y * dst_stride
        lrow = left_pred + y * cols
        cols.times do |x|
          m = obmc_mask(cols, x)
          l = clip_u8((lrow[x].to_i32 + 8) >> 4).to_i32
          drow[x] = ((m * drow[x].to_i32 + (64 - m) * l + 32) >> 6).to_u8
        end
      end
    end
  end
end
