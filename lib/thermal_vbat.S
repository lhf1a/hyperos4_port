// m2392 Flyme 12.5.1 thermal HAL. Only the ranges named by the packer
// are copied. All labels are local, at the stock image's file offsets.
// Sensor record: type +0x28, reading +0x40, severity +0x44,
// upper[7] +0x60, lower[7] +0xd4. Configuration: is_hot +0x44.
.text
.org 0x22574
// initialize_sensor: w8 = type, x9 = selected threshold record's VR field.
// Only VBAT is a lower-only record. Do not clobber the battery's hot half
// when its second, cold configuration is merged into the same sensor.
    cmp     w8, #6
    mov     w8, #0x7fc00000
    str     w8, [x9]
    ldrb    w9, [x19, #0x44]
    b.ne    .Lcommon
    cbnz    w9, .Lcommon
    dup     v0.4s, w8
    str     q0, [x27, #0x60]
    stur    q0, [x27, #0x6c]  // overlap slot 3, cover exactly 7 floats
.Lcommon:
    // Pair the original first two iterations, leave the remaining five intact.
    stp     w8, w8, [x27, #0xd4]
    stp     w8, w8, [x27, #0x7c]
    cmp     w9, #0
    mov     w9, #0xb8
    mov     w10, #0x60
    csel    x9, x9, x10, eq
    add     x9, x27, x9
    stp     w8, w8, [x9]
    mov     w10, #0x68
    nop
.if (. - .Lcommon) != 40
.error "unexpected init window"
.endif

.org 0x2342c
// estimateSeverity: w10 = stock integer hysteresis, w11 = previous
// severity, s0 = current sample, x8 = level minus 6 (initially zero).
// VBAT uses volts. Release margin 0.100 V (half the 3.2–3.0 V gap,
// about two 49.827 mV BCL ADC steps); falling trips remain unchanged.
    ldr     w12, [x0, #0x28]
    scvtf   s1, w10
    cmp     w12, #6
    b.ne    .Lprepare
    fmov    s2, #10.0
    fdiv    s1, s1, s2
.Lprepare:
    sub     x10, x11, #6
    add     x11, x0, #0x78
.Lnext:
    ldr     s2, [x11]
    ldr     s3, [x11, #0x74]
    cmp     x10, x8
    b.eq    .Lhold
    b.lt    .Lcheck
    // A rebound from 6 must not skip the 3-level release band.
    cmp     w12, #6
    b.ne    .Lcheck
.Lhold:
    fsub    s2, s2, s1
    fadd    s3, s3, s1
.Lcheck:
    fcmp    s2, s2
    b.vs    .Lcold
    fcmp    s0, s2
    b.ge    .Lhit
.Lcold:
    fcmp    s3, s3
    b.vs    .Lstep
    fcmp    s0, s3
    b.ls    .Lhit
.Lstep:
    sub     x8, x8, #1
    sub     x11, x11, #4
    cmn     x8, #7
    b.ne    .Lnext
    b       .Lnone
    nop
    nop
.org 0x234ac
.Lhit:                         // original level calculation & callback
.org 0x234b4
.Lnone:

// m2392: initThreshold's level-6 path has no next IBAT threshold.
// In that case leave both reporting trips armed, not an undefined w20.
// Retain the stock upper-slot comparisons for every other input.
.org 0x23b34
    ldr     w9, [x19, #0x28]       // HIDL temperature type
    cmp     w9, #7                 // BCL_CURRENT
    ccmp    w8, #6, #0, eq         // w8 is current severity
    b.eq    .Ldone
    .irp level,1,2,3,4
    ldr     s0, [x19, #(0x60 + 4 * \level)]
    fcmp    s0, s0
    ccmp    w8, #\level, #0, vc    // NaN: LT false
    b.lt    .Libat_select
    .endr
.org 0x23b84

.org 0x23ba0
// initThreshold has exhausted its hot thresholds. If the last is NaN
// there is no upper trip to program: never write an undefined w20.
// The low voltage table, ADC reads and kernel BCL trips are untouched.
    b.vs    .Ldone
.org 0x23bac
.Libat_select:
.org 0x23cbc
.Ldone:
