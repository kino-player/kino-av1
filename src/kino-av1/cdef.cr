module Kino::AV1
  # AV1 Specification Section 7.15 Constrained Directional Enhancement Filter (CDEF, 8-bit).
  module CDEF
    include Constants

    # Primary direction offsets: CDEF_DIRS[dir][k] = {dy, dx} for k = 0, 1
    CDEF_DIRS = StaticArray[
      StaticArray[{-1, 1}, {-2, 2}], # 0: 45 deg
      StaticArray[{0, 1}, {-1, 2}],  # 1: 22.5 deg
      StaticArray[{0, 1}, {0, 2}],   # 2: 0 deg (horizontal)
      StaticArray[{0, 1}, {1, 2}],   # 3: -22.5 deg
      StaticArray[{1, 1}, {2, 2}],   # 4: -45 deg
      StaticArray[{1, 0}, {2, 1}],   # 5: -67.5 deg
      StaticArray[{1, 0}, {2, 0}],   # 6: 90 deg (vertical)
      StaticArray[{1, 0}, {2, -1}],  # 7: 112.5 deg
    ]

    DIV_TABLE = StaticArray[0, 840, 420, 280, 210, 168, 140, 120, 105]

    @[AlwaysInline]
    private def self.constrain(diff : Int32, threshold : Int32, damping : Int32) : Int32
      return 0 if threshold == 0
      d = damping - (threshold.bit_length - 1)
      d = 0 if d < 0
      sign = diff < 0 ? -1 : 1
      adiff = diff.abs
      v = threshold - (adiff >> d)
      v = 0 if v < 0
      sign * (adiff < v ? adiff : v)
    end

    # AV1 Spec Section 7.15.2: cdef_get_direction on an 8x8 luma block.
    # Returns `{best_dir, var}`.
    private def self.find_direction(src : Pointer(UInt8), stride : Int32) : {Int32, Int32}
      partial = StaticArray(Int32, 120).new(0)
      8.times do |i|
        row = src + i * stride
        8.times do |j|
          x = row[j].to_i32 - 128
          partial[0 * 15 + i + j] += x
          partial[1 * 15 + i + (j >> 1)] += x
          partial[2 * 15 + i] += x
          partial[3 * 15 + 3 + i - (j >> 1)] += x
          partial[4 * 15 + 7 + i - j] += x
          partial[5 * 15 + 3 - (i >> 1) + j] += x
          partial[6 * 15 + j] += x
          partial[7 * 15 + (i >> 1) + j] += x
        end
      end

      cost = StaticArray(Int32, 8).new(0)
      8.times do |i|
        p2 = partial[2 * 15 + i]
        p6 = partial[6 * 15 + i]
        cost[2] += p2 * p2
        cost[6] += p6 * p6
      end
      cost[2] *= DIV_TABLE[8]
      cost[6] *= DIV_TABLE[8]

      7.times do |i|
        div = DIV_TABLE[i + 1]
        p0a = partial[0 * 15 + i]; p0b = partial[0 * 15 + 14 - i]
        p4a = partial[4 * 15 + i]; p4b = partial[4 * 15 + 14 - i]
        cost[0] += (p0a * p0a + p0b * p0b) * div
        cost[4] += (p4a * p4a + p4b * p4b) * div
      end
      p0_7 = partial[0 * 15 + 7]
      p4_7 = partial[4 * 15 + 7]
      cost[0] += p0_7 * p0_7 * DIV_TABLE[8]
      cost[4] += p4_7 * p4_7 * DIV_TABLE[8]

      {1, 3, 5, 7}.each do |d|
        4.times do |i|
          pa = partial[d * 15 + 3 + i]
          cost[d] += pa * pa * DIV_TABLE[8]
        end
        3.times do |i|
          pa = partial[d * 15 + i]
          pb = partial[d * 15 + 10 - i]
          cost[d] += (pa * pa + pb * pb) * DIV_TABLE[2 * i + 2]
        end
      end

      best_dir = 0
      best_cost = cost[0]
      (1...8).each do |d|
        if cost[d] > best_cost
          best_cost = cost[d]
          best_dir = d
        end
      end

      var = (best_cost - cost[(best_dir + 4) & 7]) >> 10
      {best_dir, var}
    end

    private def self.filter_block(
      src : Pointer(UInt8),
      dst : Pointer(UInt8),
      stride : Int32,
      x0 : Int32,
      y0 : Int32,
      bw : Int32,
      bh : Int32,
      plane_w : Int32,
      plane_h : Int32,
      pri_strength : Int32,
      sec_strength : Int32,
      dir : Int32,
      damping : Int32,
    ) : Nil
      pri_taps = (pri_strength & 1) != 0 ? StaticArray[3, 3] : StaticArray[4, 2]
      sec_taps = StaticArray[2, 1]
      dir_p = CDEF_DIRS[dir]
      dir_s1 = CDEF_DIRS[(dir + 2) & 7]
      dir_s2 = CDEF_DIRS[(dir + 6) & 7]

      bh.times do |y|
        py = y0 + y
        next if py >= plane_h
        bw.times do |x|
          px = x0 + x
          next if px >= plane_w

          center = src[py * stride + px].to_i32
          min_v = center
          max_v = center
          sum = 0

          2.times do |k|
            dy, dx = dir_p[k]
            # Primary +
            ny = py + dy
            nx = px + dx
            if ny >= 0 && ny < plane_h && nx >= 0 && nx < plane_w
              p = src[ny * stride + nx].to_i32
              sum += pri_taps[k] * constrain(p - center, pri_strength, damping)
              min_v = p if p < min_v
              max_v = p if p > max_v
            end
            # Primary -
            ny = py - dy
            nx = px - dx
            if ny >= 0 && ny < plane_h && nx >= 0 && nx < plane_w
              p = src[ny * stride + nx].to_i32
              sum += pri_taps[k] * constrain(p - center, pri_strength, damping)
              min_v = p if p < min_v
              max_v = p if p > max_v
            end

            if sec_strength > 0
              {dir_s1[k], dir_s2[k]}.each do |sdy, sdx|
                # Secondary +
                ny = py + sdy
                nx = px + sdx
                if ny >= 0 && ny < plane_h && nx >= 0 && nx < plane_w
                  p = src[ny * stride + nx].to_i32
                  sum += sec_taps[k] * constrain(p - center, sec_strength, damping)
                  min_v = p if p < min_v
                  max_v = p if p > max_v
                end
                # Secondary -
                ny = py - sdy
                nx = px - sdx
                if ny >= 0 && ny < plane_h && nx >= 0 && nx < plane_w
                  p = src[ny * stride + nx].to_i32
                  sum += sec_taps[k] * constrain(p - center, sec_strength, damping)
                  min_v = p if p < min_v
                  max_v = p if p > max_v
                end
              end
            end
          end

          val = center + ((8 + sum - (sum < 0 ? 1 : 0)) >> 4)
          val = min_v if val < min_v
          val = max_v if val > max_v
          dst[py * stride + px] = val.to_u8
        end
      end
    end

    # Applies CDEF in-place to `fb` (using temporary pre-CDEF plane copies).
    def self.apply(fb : FrameBuffer, fh : FullFrameHeader, seq : SequenceHeader) : Nil
      return if fh.coded_lossless || fh.allow_intrabc || !seq.enable_cdef?

      # Check if any CDEF strength is non-zero
      num_cdef = 1 << fh.cdef_bits
      any_y = false
      any_uv = false
      num_cdef.times do |i|
        any_y = true if fh.cdef_y_pri_strength[i] > 0 || fh.cdef_y_sec_strength[i] > 0
        any_uv = true if fh.cdef_uv_pri_strength[i] > 0 || fh.cdef_uv_sec_strength[i] > 0
      end
      return unless any_y || any_uv

      y_src = fb.y_plane.dup
      u_src = any_uv ? fb.u_plane.dup : Bytes.empty
      v_src = any_uv ? fb.v_plane.dup : Bytes.empty

      y_ptr = y_src.to_unsafe
      u_ptr = u_src.to_unsafe
      v_ptr = v_src.to_unsafe
      y_dst = fb.y_plane.to_unsafe
      u_dst = fb.u_plane.to_unsafe
      v_dst = fb.v_plane.to_unsafe

      damping_y = fh.cdef_damping
      damping_uv = fh.cdef_damping - 1

      # Process every 8x8 luma block (2x2 MI units)
      mi_r = 0
      while mi_r < fb.mi_rows
        mi_c = 0
        while mi_c < fb.mi_cols
          cdef_i = fb.cdef_idx[(mi_r >> 4) * fb.cdef_cols + (mi_c >> 4)].to_i32
          if cdef_i >= 0
            # Check if any 4x4 MI in this 8x8 block is non-skipped
            active = false
            2.times do |dr|
              break if mi_r + dr >= fb.mi_rows
              2.times do |dc|
                break if mi_c + dc >= fb.mi_cols
                if fb.mi_skip[(mi_r + dr) * fb.mi_cols + (mi_c + dc)] == 0_u8
                  active = true
                  break
                end
              end
              break if active
            end

            if active
              y_pri = fh.cdef_y_pri_strength[cdef_i]
              y_sec = fh.cdef_y_sec_strength[cdef_i]
              uv_pri = fh.cdef_uv_pri_strength[cdef_i]
              uv_sec = fh.cdef_uv_sec_strength[cdef_i]

              if y_pri > 0 || y_sec > 0 || uv_pri > 0 || uv_sec > 0
                x0 = mi_c * 4
                y0 = mi_r * 4
                dir, var = find_direction(y_ptr + y0 * fb.y_stride + x0, fb.y_stride)

                if y_pri > 0 || y_sec > 0
                  adj_pri = if y_pri > 0 && var > 0
                              var_log = Math.min(var.bit_length - 1, 12)
                              (y_pri * (4 + var_log) + 8) >> 4
                            else
                              0
                            end
                  filter_block(
                    y_ptr, y_dst, fb.y_stride,
                    x0, y0, 8, 8, fb.width, fb.height,
                    adj_pri, y_sec, dir, damping_y,
                  )
                end

                if uv_pri > 0 || uv_sec > 0
                  filter_block(
                    u_ptr, u_dst, fb.uv_stride,
                    x0 >> 1, y0 >> 1, 4, 4, fb.uv_width, fb.uv_height,
                    uv_pri, uv_sec, dir, damping_uv,
                  )
                  filter_block(
                    v_ptr, v_dst, fb.uv_stride,
                    x0 >> 1, y0 >> 1, 4, 4, fb.uv_width, fb.uv_height,
                    uv_pri, uv_sec, dir, damping_uv,
                  )
                end
              end
            end
          end
          mi_c += 2
        end
        mi_r += 2
      end
    end
  end
end
