#!/usr/bin/env python3
"""
Patch HyperOS 4 /product/app/MIUISystemUIPlugin/MIUISystemUIPlugin.apk so the
hardware-button floating volume dialog (mNeedShowDialog == true) appears on the
LEFT edge matching the Meizu 20 INFINITY (m2392) physical volume buttons, while
leaving the Control Center volume panel (mNeedShowDialog == false) untouched.

Changes applied to com/android/systemui/miui/volume/MiuiVolumeDialogMotion:
  1) volumeShowLeft(): return mNeedShowDialog instead of FlipUtils.isFlipTiny() && mIsCutoutLeft.
  2) Add getInsetLeft(): mirror of getInsetRight() (0 in rotation 0;
     max(cutout.safeInsetLeft, stableInsetLeft) in rotation 1; stableInsetLeft in rotation 3).
  3) getCollapsedStates(): when volumeShowLeft(), use getInsetLeft(), Gravity.LEFT (0x3)
     for both GRAVITY and LAYOUT_GRAVITY, leftMargin = margin, rightMargin = 0.
  4) getExpandedStates(): when volumeShowLeft(), use getInsetLeft(), Gravity.LEFT (0x3)
     for both GRAVITY and LAYOUT_GRAVITY, leftMargin = margin, rightMargin = 0.
  5) getShowX(): when volumeShowLeft(), return getSeekbarMarginRight() + getInsetLeft()
     (instead of unconditionally subtracting getInsetRight() in landscape).
  6) updateExpandBgSize(): when volumeShowLeft(), use getInsetLeft(), set gravity = LEFT,
     leftMargin/marginStart = offset, rightMargin/marginEnd = 0.
  7) updateSuperVolumeState(): when volumeShowLeft(), use getInsetLeft(), set gravity = LEFT,
     leftMargin/marginStart = offset, rightMargin/marginEnd = 0.
  8) updateShadowState(): when volumeShowLeft(), read expandBg.leftMargin and
     volumeView.leftMargin, compute shadow offset symmetrically, set gravity = LEFT,
     leftMargin/marginStart = offset, rightMargin/marginEnd = 0.

Note: getDismissX() already returns -(mVolumeView.getWidth() + offset) when
volumeShowLeft() is true, so show/dismiss slide animations move from/to the left edge.

Usage:
  patch_volume_left.py <MIUISystemUIPlugin_dir_or_apk> [out_apk]
    - If arg 1 is a directory (e.g. $PRODUCT/app/MIUISystemUIPlugin), patches
      MIUISystemUIPlugin.apk in place and removes stale oat/ and .fsv_meta files.
    - If arg 1 is an APK path and out_apk is given, writes the patched APK to out_apk.
"""
import os
import shutil
import subprocess
import sys
import tempfile
import zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "flyme_nfc_wallet"))
from apk_v3_preserve import dex_api_level, repack_and_preserve_v3  # noqa: E402

BAKSMALI = shutil.which("baksmali") or "baksmali"
SMALI = shutil.which("smali") or "smali"

TARGET_CLASS = "com/android/systemui/miui/volume/MiuiVolumeDialogMotion.smali"


def replace_once(text: str, old: str, new: str, label: str) -> str:
    count = text.count(old)
    if count != 1:
        raise RuntimeError(f"[{label}] expected exactly 1 match, found {count}")
    return text.replace(old, new, 1)


def patch_motion_smali(smali_path: str) -> None:
    with open(smali_path, "r", encoding="utf-8") as f:
        text = f.read()

    if "m2392_volume_left_patched" in text or "method private getInsetLeft()I" in text:
        raise RuntimeError(f"{smali_path} appears to be already patched")

    # 1) volumeShowLeft(): return mNeedShowDialog
    text = replace_once(
        text,
        """\
.method public volumeShowLeft()Z
    .registers 2

    invoke-static {}, Lmiui/systemui/util/FlipUtils;->isFlipTiny()Z

    move-result v0

    if-eqz v0, :cond_c

    iget-boolean p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mIsCutoutLeft:Z

    if-eqz p0, :cond_c

    const/4 p0, 0x1

    goto :goto_d

    :cond_c
    const/4 p0, 0x0

    :goto_d
    return p0
.end method""",
        """\
.method public volumeShowLeft()Z
    .registers 2

    iget-boolean p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mNeedShowDialog:Z

    return p0
.end method""",
        "volumeShowLeft",
    )

    # 2) Add getInsetLeft()I right before getInsetRight()I
    inset_left_method = """\
.method private getInsetLeft()I
    .registers 4

    iget-object v0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mDisplay:Landroid/view/Display;

    const/4 v1, 0x0

    if-nez v0, :cond_m2392_ok0

    return v1

    :cond_m2392_ok0
    invoke-virtual {v0}, Landroid/view/Display;->getRotation()I

    move-result v0

    if-nez v0, :cond_m2392_ok1

    return v1

    :cond_m2392_ok1
    iget-object p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {p0}, Landroid/view/View;->getRootWindowInsets()Landroid/view/WindowInsets;

    move-result-object p0

    if-nez p0, :cond_m2392_ok2

    return v1

    :cond_m2392_ok2
    invoke-virtual {p0}, Landroid/view/WindowInsets;->getStableInsetLeft()I

    move-result v2

    const/4 v1, 0x1

    if-ne v0, v1, :cond_m2392_done

    invoke-virtual {p0}, Landroid/view/WindowInsets;->getDisplayCutout()Landroid/view/DisplayCutout;

    move-result-object p0

    if-eqz p0, :cond_m2392_done

    invoke-virtual {p0}, Landroid/view/DisplayCutout;->getSafeInsetLeft()I

    move-result p0

    invoke-static {p0, v2}, Ljava/lang/Math;->max(II)I

    move-result v2

    :cond_m2392_done
    return v2
.end method

.method private getInsetRight()I"""
    text = replace_once(
        text,
        ".method private getInsetRight()I",
        inset_left_method,
        "add getInsetLeft",
    )

    # 3) getCollapsedStates(): inset + gravity + left/right margins
    text = replace_once(
        text,
        """\
.method private getCollapsedStates()Lcom/android/systemui/miui/ViewStateGroup;
    .registers 12

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v0""",
        """\
.method private getCollapsedStates()Lcom/android/systemui/miui/ViewStateGroup;
    .registers 12

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v0

    if-eqz v0, :cond_m2392_cr

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetLeft()I

    move-result v0

    goto :goto_m2392_ci

    :cond_m2392_cr
    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v0

    :goto_m2392_ci""",
        "getCollapsedStates inset",
    )

    text = replace_once(
        text,
        """\
    iget-object v3, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v3}, Landroid/view/View;->getId()I

    move-result v3

    const/16 v4, 0xc

    sget v5, Lcom/android/systemui/miui/volume/R$integer;->miui_volume_dialog_gravity:I

    invoke-virtual {v2, v3, v4, v5}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addStateWithIntRes(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v2

    iget-object v3, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v3}, Landroid/view/View;->getId()I

    move-result v3

    sget v4, Lcom/android/systemui/miui/volume/R$integer;->miui_volume_dialog_gravity_collapsed:I

    const/4 v5, 0x1

    invoke-virtual {v2, v3, v5, v4}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addStateWithIntRes(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v2""",
        """\
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v3

    if-eqz v3, :cond_m2392_cgr

    iget-object v3, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v3}, Landroid/view/View;->getId()I

    move-result v3

    const/16 v4, 0xc

    const/4 v5, 0x3

    invoke-virtual {v2, v3, v4, v5}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v2

    iget-object v3, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v3}, Landroid/view/View;->getId()I

    move-result v3

    const/4 v4, 0x1

    invoke-virtual {v2, v3, v4, v5}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v2

    const/4 v5, 0x1

    goto :goto_m2392_cgd

    :cond_m2392_cgr
    iget-object v3, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v3}, Landroid/view/View;->getId()I

    move-result v3

    const/16 v4, 0xc

    sget v5, Lcom/android/systemui/miui/volume/R$integer;->miui_volume_dialog_gravity:I

    invoke-virtual {v2, v3, v4, v5}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addStateWithIntRes(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v2

    iget-object v3, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v3}, Landroid/view/View;->getId()I

    move-result v3

    sget v4, Lcom/android/systemui/miui/volume/R$integer;->miui_volume_dialog_gravity_collapsed:I

    const/4 v5, 0x1

    invoke-virtual {v2, v3, v5, v4}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addStateWithIntRes(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v2

    :goto_m2392_cgd""",
        "getCollapsedStates gravity",
    )

    text = replace_once(
        text,
        """\
    iget-object v2, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v2}, Landroid/view/View;->getId()I

    move-result v2

    const/4 v3, 0x7

    invoke-virtual {v0, v2, v3, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0""",
        """\
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v2

    if-eqz v2, :cond_m2392_cmr

    iget-object v2, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v2}, Landroid/view/View;->getId()I

    move-result v2

    const/4 v3, 0x5

    invoke-virtual {v0, v2, v3, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0

    iget-object v2, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v2}, Landroid/view/View;->getId()I

    move-result v2

    const/4 v3, 0x7

    const/4 v1, 0x0

    invoke-virtual {v0, v2, v3, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0

    goto :goto_m2392_cmd

    :cond_m2392_cmr
    iget-object v2, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v2}, Landroid/view/View;->getId()I

    move-result v2

    const/4 v3, 0x7

    invoke-virtual {v0, v2, v3, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0

    :goto_m2392_cmd""",
        "getCollapsedStates margin",
    )

    # 4) getExpandedStates(): inset + gravity + left/right margins
    text = replace_once(
        text,
        """\
.method private getExpandedStates()Lcom/android/systemui/miui/ViewStateGroup;
    .registers 12

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v0""",
        """\
.method private getExpandedStates()Lcom/android/systemui/miui/ViewStateGroup;
    .registers 12

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v0

    if-eqz v0, :cond_m2392_er

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetLeft()I

    move-result v0

    goto :goto_m2392_ei

    :cond_m2392_er
    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v0

    :goto_m2392_ei""",
        "getExpandedStates inset",
    )

    text = replace_once(
        text,
        """\
    const/4 v8, 0x1

    const v9, 0x800005

    invoke-virtual {v6, v7, v8, v9}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;""",
        """\
    const/4 v8, 0x1

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v9

    if-eqz v9, :cond_m2392_egr

    const/4 v9, 0x3

    goto :goto_m2392_egd

    :cond_m2392_egr
    const v9, 0x800005

    :goto_m2392_egd
    invoke-virtual {v6, v7, v8, v9}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;""",
        "getExpandedStates gravity",
    )

    text = replace_once(
        text,
        """\
    iget-object v6, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v6}, Landroid/view/View;->getId()I

    move-result v6

    const/4 v7, 0x7

    invoke-virtual {v0, v6, v7, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0""",
        """\
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v6

    if-eqz v6, :cond_m2392_emr

    iget-object v6, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v6}, Landroid/view/View;->getId()I

    move-result v6

    const/4 v7, 0x5

    invoke-virtual {v0, v6, v7, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0

    iget-object v6, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v6}, Landroid/view/View;->getId()I

    move-result v6

    const/4 v7, 0x7

    const/4 v1, 0x0

    invoke-virtual {v0, v6, v7, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0

    goto :goto_m2392_emd

    :cond_m2392_emr
    iget-object v6, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v6}, Landroid/view/View;->getId()I

    move-result v6

    const/4 v7, 0x7

    invoke-virtual {v0, v6, v7, v1}, Lcom/android/systemui/miui/ViewStateGroup$Builder;->addState(III)Lcom/android/systemui/miui/ViewStateGroup$Builder;

    move-result-object v0

    :goto_m2392_emd""",
        "getExpandedStates margin",
    )

    # 5) getShowX(): add getInsetLeft() when volumeShowLeft(), else subtract getInsetRight() in landscape
    text = replace_once(
        text,
        """\
    :goto_2b
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->isLandscape()Z

    move-result v1

    if-eqz v1, :cond_36

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result p0

    sub-int/2addr v0, p0

    :cond_36
    return v0""",
        """\
    :goto_2b
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v1

    if-eqz v1, :cond_m2392_sxr

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetLeft()I

    move-result p0

    add-int/2addr v0, p0

    goto :goto_36

    :cond_m2392_sxr
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->isLandscape()Z

    move-result v1

    if-eqz v1, :cond_36

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result p0

    sub-int/2addr v0, p0

    :cond_36
    :goto_36
    return v0""",
        "getShowX",
    )

    # 6) updateExpandBgSize(): inset + gravity + start/left margin
    text = replace_once(
        text,
        """\
    iget-boolean v2, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mNeedShowDialog:Z

    if-eqz v2, :cond_47

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v2

    goto :goto_48""",
        """\
    iget-boolean v2, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mNeedShowDialog:Z

    if-eqz v2, :cond_47

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v2

    if-eqz v2, :cond_m2392_bgr

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetLeft()I

    move-result v2

    goto :goto_48

    :cond_m2392_bgr
    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v2

    goto :goto_48""",
        "updateExpandBgSize inset",
    )

    text = replace_once(
        text,
        """\
    iput v2, v1, Landroid/view/ViewGroup$MarginLayoutParams;->topMargin:I

    invoke-virtual {v1, v0}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    iget-object p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mExpandBgView:Landroid/view/View;""",
        """\
    iput v2, v1, Landroid/view/ViewGroup$MarginLayoutParams;->topMargin:I

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v2

    if-eqz v2, :cond_m2392_bgmr

    instance-of v2, v1, Landroid/widget/FrameLayout$LayoutParams;

    if-eqz v2, :cond_m2392_bgng

    move-object v2, v1

    check-cast v2, Landroid/widget/FrameLayout$LayoutParams;

    const/4 v3, 0x3

    iput v3, v2, Landroid/widget/FrameLayout$LayoutParams;->gravity:I

    :cond_m2392_bgng
    const/4 v2, 0x0

    invoke-virtual {v1, v2}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    invoke-virtual {v1, v0}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginStart(I)V

    iput v2, v1, Landroid/view/ViewGroup$MarginLayoutParams;->rightMargin:I

    iput v0, v1, Landroid/view/ViewGroup$MarginLayoutParams;->leftMargin:I

    goto :goto_m2392_bgmd

    :cond_m2392_bgmr
    invoke-virtual {v1, v0}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    :goto_m2392_bgmd
    iget-object p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mExpandBgView:Landroid/view/View;""",
        "updateExpandBgSize gravity/margin",
    )

    # 7) updateSuperVolumeState(): inset + gravity + start/left margin
    text = replace_once(
        text,
        """\
    iget-object v1, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mContext:Landroid/content/Context;

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v2

    invoke-static {v1, v2}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogRes;->getSuperVolumeMarginEnd(Landroid/content/Context;I)I

    move-result v1

    invoke-virtual {v0, v1}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    iget-object p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mSuperVolume:Landroid/view/View;""",
        """\
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v1

    if-eqz v1, :cond_m2392_svr

    iget-object v1, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mContext:Landroid/content/Context;

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetLeft()I

    move-result v2

    invoke-static {v1, v2}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogRes;->getSuperVolumeMarginEnd(Landroid/content/Context;I)I

    move-result v1

    instance-of v2, v0, Landroid/widget/FrameLayout$LayoutParams;

    if-eqz v2, :cond_m2392_svng

    move-object v2, v0

    check-cast v2, Landroid/widget/FrameLayout$LayoutParams;

    const/4 v3, 0x3

    iput v3, v2, Landroid/widget/FrameLayout$LayoutParams;->gravity:I

    :cond_m2392_svng
    const/4 v2, 0x0

    invoke-virtual {v0, v2}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    invoke-virtual {v0, v1}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginStart(I)V

    iput v2, v0, Landroid/view/ViewGroup$MarginLayoutParams;->rightMargin:I

    iput v1, v0, Landroid/view/ViewGroup$MarginLayoutParams;->leftMargin:I

    goto :goto_m2392_svmd

    :cond_m2392_svr
    iget-object v1, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mContext:Landroid/content/Context;

    invoke-direct {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->getInsetRight()I

    move-result v2

    invoke-static {v1, v2}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogRes;->getSuperVolumeMarginEnd(Landroid/content/Context;I)I

    move-result v1

    invoke-virtual {v0, v1}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    :goto_m2392_svmd
    iget-object p0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mSuperVolume:Landroid/view/View;""",
        "updateSuperVolumeState",
    )

    # 8) updateShadowState(): leftMargin/gravity when volumeShowLeft()
    text = replace_once(
        text,
        """\
    iget-object v8, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mContext:Landroid/content/Context;

    iget-boolean v9, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mExpanded:Z

    invoke-virtual {v0}, Landroid/view/ViewGroup$MarginLayoutParams;->getMarginEnd()I

    move-result v10

    iget v11, v0, Landroid/view/ViewGroup$MarginLayoutParams;->width:I

    iget-object v0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v0}, Landroid/view/View;->getWidth()I

    move-result v12

    iget-object v0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v0}, Landroid/view/View;->getLayoutParams()Landroid/view/ViewGroup$LayoutParams;

    move-result-object v0

    check-cast v0, Landroid/view/ViewGroup$MarginLayoutParams;

    invoke-virtual {v0}, Landroid/view/ViewGroup$MarginLayoutParams;->getMarginEnd()I

    move-result v13

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->isDualVolume()Z

    move-result v14

    invoke-static/range {v8 .. v14}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogRes;->getShadowMarginEnd(Landroid/content/Context;ZIIIIZ)I

    move-result v0

    invoke-virtual {v7, v0}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V""",
        """\
    iget-object v8, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mContext:Landroid/content/Context;

    iget-boolean v9, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mExpanded:Z

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v10

    if-eqz v10, :cond_m2392_shbg_r

    iget v10, v0, Landroid/view/ViewGroup$MarginLayoutParams;->leftMargin:I

    goto :goto_m2392_shbg_d

    :cond_m2392_shbg_r
    invoke-virtual {v0}, Landroid/view/ViewGroup$MarginLayoutParams;->getMarginEnd()I

    move-result v10

    :goto_m2392_shbg_d
    iget v11, v0, Landroid/view/ViewGroup$MarginLayoutParams;->width:I

    iget-object v0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v0}, Landroid/view/View;->getWidth()I

    move-result v12

    iget-object v0, p0, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->mVolumeView:Landroid/view/View;

    invoke-virtual {v0}, Landroid/view/View;->getLayoutParams()Landroid/view/ViewGroup$LayoutParams;

    move-result-object v0

    check-cast v0, Landroid/view/ViewGroup$MarginLayoutParams;

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v13

    if-eqz v13, :cond_m2392_shvv_r

    iget v13, v0, Landroid/view/ViewGroup$MarginLayoutParams;->leftMargin:I

    goto :goto_m2392_shvv_d

    :cond_m2392_shvv_r
    invoke-virtual {v0}, Landroid/view/ViewGroup$MarginLayoutParams;->getMarginEnd()I

    move-result v13

    :goto_m2392_shvv_d
    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->isDualVolume()Z

    move-result v14

    invoke-static/range {v8 .. v14}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogRes;->getShadowMarginEnd(Landroid/content/Context;ZIIIIZ)I

    move-result v0

    invoke-virtual {p0}, Lcom/android/systemui/miui/volume/MiuiVolumeDialogMotion;->volumeShowLeft()Z

    move-result v1

    if-eqz v1, :cond_m2392_shmr

    instance-of v1, v7, Landroid/widget/FrameLayout$LayoutParams;

    if-eqz v1, :cond_m2392_shng

    move-object v1, v7

    check-cast v1, Landroid/widget/FrameLayout$LayoutParams;

    const/4 v2, 0x3

    iput v2, v1, Landroid/widget/FrameLayout$LayoutParams;->gravity:I

    :cond_m2392_shng
    const/4 v1, 0x0

    invoke-virtual {v7, v1}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    invoke-virtual {v7, v0}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginStart(I)V

    iput v1, v7, Landroid/view/ViewGroup$MarginLayoutParams;->rightMargin:I

    iput v0, v7, Landroid/view/ViewGroup$MarginLayoutParams;->leftMargin:I

    goto :goto_m2392_shmd

    :cond_m2392_shmr
    invoke-virtual {v7, v0}, Landroid/view/ViewGroup$MarginLayoutParams;->setMarginEnd(I)V

    :goto_m2392_shmd""",
        "updateShadowState",
    )

    with open(smali_path, "w", encoding="utf-8") as f:
        f.write(text)


def main() -> None:
    if len(sys.argv) not in (2, 3):
        print(f"Usage: {sys.argv[0]} <MIUISystemUIPlugin_dir_or_apk> [out_apk]", file=sys.stderr)
        sys.exit(2)

    target = sys.argv[1]
    if os.path.isdir(target):
        if len(sys.argv) != 2:
            raise ValueError("Do not pass out_apk when arg1 is a directory")
        apk_path = os.path.join(target, "MIUISystemUIPlugin.apk")
        out_apk = apk_path
        app_dir = target
    else:
        apk_path = target
        out_apk = sys.argv[2] if len(sys.argv) == 3 else apk_path
        app_dir = None

    if not os.path.isfile(apk_path):
        raise FileNotFoundError(apk_path)

    with tempfile.TemporaryDirectory(prefix="m2392_vol_left_") as tmp:
        orig_dex = os.path.join(tmp, "classes.dex")
        with zipfile.ZipFile(apk_path, "r") as z:
            data = z.read("classes.dex")
        with open(orig_dex, "wb") as f:
            f.write(data)

        api = dex_api_level(orig_dex)
        smali_dir = os.path.join(tmp, "smali")
        subprocess.check_call([BAKSMALI, "d", "-a", str(api), orig_dex, "-o", smali_dir])

        target_smali = os.path.join(smali_dir, TARGET_CLASS)
        if not os.path.isfile(target_smali):
            raise FileNotFoundError(f"Missing {TARGET_CLASS} in classes.dex")
        patch_motion_smali(target_smali)

        new_dex = os.path.join(tmp, "classes_new.dex")
        subprocess.check_call([SMALI, "a", "-a", str(api), smali_dir, "-o", new_dex])
        with open(new_dex, "rb") as f:
            new_dex_bytes = f.read()

        tmp_out = os.path.join(tmp, "MIUISystemUIPlugin.apk")
        repack_and_preserve_v3(apk_path, tmp_out, {"classes.dex": new_dex_bytes})
        os.makedirs(os.path.dirname(os.path.abspath(out_apk)), exist_ok=True)
        shutil.copyfile(tmp_out, out_apk)
        os.chmod(out_apk, 0o644)

    if app_dir is not None:
        oat_dir = os.path.join(app_dir, "oat")
        if os.path.isdir(oat_dir):
            shutil.rmtree(oat_dir)
        fsv_meta = apk_path + ".fsv_meta"
        if os.path.exists(fsv_meta):
            os.remove(fsv_meta)

    print(f"Patched {out_apk} (left-side volume dialog, api={api}, {os.path.getsize(out_apk)} bytes)")


if __name__ == "__main__":
    main()
