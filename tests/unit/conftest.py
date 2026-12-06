# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

"""Pytest collection configuration for cleanroom checkouts without a local games/ VFS tree."""

from __future__ import annotations

from pathlib import Path
import pytest

REPO_ROOT = Path(__file__).resolve().parents[2]

LOCAL_GAMES_VFS_ONLY_MODULES = frozenset(
    {
        "test_cinematic_theater_media.py",
        "test_fakeplayer_and_local_match_stats.py",
        "test_hero_avatar_rig_clip_integrity.py",
        "test_ingame_esc_and_options_chat.py",
        "test_learnatorium_items_vfs_parity.py",
        "test_linux_hotfix_bundle.py",
        "test_lobby_ready_button_all_modes.py",
        "test_map_cvar_isolation.py",
        "test_native_rmlui_dev_hud.py",
        "test_native_rmlui_motd.py",
        "test_native_vulkan_pipeline.py",
        "test_native_zlib_libdeflate_proxy.py",
        "test_no_tokens_disconnect_guard.py",
        "test_opengl_glsl_shaders.py",
        "test_phase2_3_4_latency_and_stutter.py",
        "test_terrain_shader_and_textures.py",
        "test_tri_studio_bot_tactics.py",
        "test_windows_hotfix_bundle.py",
    }
)


def pytest_collection_modifyitems(config: pytest.Config, items: list[pytest.Item]) -> None:
    if (REPO_ROOT / "games").is_dir():
        return

    skip_local_vfs = pytest.mark.skip(
        reason="Requires local games/ VFS overlay tree (excluded from cleanroom export)"
    )
    for item in items:
        item_path = Path(str(item.fspath))
        if item_path.name in LOCAL_GAMES_VFS_ONLY_MODULES:
            item.add_marker(skip_local_vfs)
