#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
# SPDX-FileCopyrightText: 2026 guccidonut and Project KONGOR V Contributors
# Project KONGOR V (https://github.com/guccid0nut/PKV)

"""
ProjectKongor Interactive Documentation Portal Builder & "Ask Kongor AI" Generator.
Extracts all repository READMEs, guides, .csproj metadata, classes, methods,
and XML doc comments, generating an interactive documentation portal with
a zero-API-key conversational AI codebase assistant.
"""

from __future__ import annotations

import json
import os
import re
import sys
import xml.etree.ElementTree as ET

try:
    from .extract_symbols import DeepSymbolExtractor
except ImportError:
    from extract_symbols import DeepSymbolExtractor

def _find_repo_root() -> str:
    curr = os.path.abspath(os.path.dirname(__file__))
    while curr and os.path.dirname(curr) != curr:
        if os.path.exists(os.path.join(curr, "Directory.Build.props")):
            return curr
        curr = os.path.dirname(curr)
    return os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))

REPO_ROOT = _find_repo_root()
DOCS_DIR = os.path.join(REPO_ROOT, "docs")
SITE_DIR = os.path.join(DOCS_DIR, "_site")


def read_file(path: str) -> str:
    if os.path.isfile(path):
        try:
            with open(path, "r", encoding="utf-8", errors="ignore") as f:
                return f.read()
        except Exception:
            return ""
    return ""


def get_csproj_info(dir_path: str):
    packages = []
    framework = "net10.0"
    assembly = os.path.basename(dir_path)
    description = ""
    for root, _, files in os.walk(dir_path):
        for f in files:
            if f.endswith(".csproj"):
                try:
                    tree = ET.parse(os.path.join(root, f))
                    root_elem = tree.getroot()
                    tf = root_elem.find(".//TargetFramework")
                    if tf is not None and tf.text:
                        framework = tf.text
                    an = root_elem.find(".//AssemblyName")
                    if an is not None and an.text:
                        assembly = an.text
                    desc = root_elem.find(".//Description")
                    if desc is not None and desc.text:
                        description = desc.text
                    for pr in root_elem.findall(".//PackageReference"):
                        inc = pr.get("Include")
                        ver = pr.get("Version", "")
                        if inc:
                            packages.append(f"{inc} {ver}".strip())
                except Exception:
                    pass
    return framework, assembly, description, sorted(list(set(packages)))


def build_portal():
    os.makedirs(SITE_DIR, exist_ok=True)

    # 1. Run Deep Symbol Extraction across C# and Python files
    extractor = DeepSymbolExtractor(REPO_ROOT)
    symbol_data = extractor.extract_all()

    # Save symbol database
    with open(os.path.join(SITE_DIR, "symbols.json"), "w", encoding="utf-8") as sf:
        json.dump(symbol_data, sf, indent=2)

    # Copy images
    src_images = os.path.join(DOCS_DIR, "images")
    dst_images = os.path.join(SITE_DIR, "images")
    if os.path.isdir(src_images):
        os.makedirs(dst_images, exist_ok=True)
        for img in os.listdir(src_images):
            s = os.path.join(src_images, img)
            d = os.path.join(dst_images, img)
            if os.path.isfile(s):
                with open(s, "rb") as sf, open(d, "wb") as df:
                    df.write(sf.read())

    articles = {}

    # 2. General Guides
    general_guides = [
        ("overview", "🚀 Project Overview & Architecture", "docs/specs/replay-renderer-spec.md", "Getting Started"),
        ("cli-guide", "💻 Unified CLI Reference Guide", "docs/guides/cli-reference.md", "Getting Started"),
        ("architecture", "🗺️ Ecosystem Architecture Map", "docs/architecture/ecosystem.md", "Getting Started"),
        ("master-readme", "📖 Master Ecosystem README", "README.md", "Getting Started")
    ]

    for doc_id, title, rel_p, cat in general_guides:
        content = read_file(os.path.join(REPO_ROOT, rel_p))
        if content:
            articles[doc_id] = {
                "id": doc_id,
                "title": title,
                "category": cat,
                "rel_path": rel_p,
                "framework": "Docs",
                "packages": [],
                "content": content,
                "classes": []
            }

    # 3. Applications, Services, Libraries, Extensions, Tools
    components = [
        ("apps-willowmaker", "WILLOWMAKER Game Launcher", "src/apps/willowmaker", "Applications"),
        ("apps-compel", "COMPEL Fleet Manager", "src/apps/compel", "Applications"),
        ("apps-control-panel", "NEXUS Control Panel GUI", "src/apps/control-panel", "Applications"),
        ("apps-compel-gui", "COMPEL Fleet GUI", "src/apps/compel-gui", "Applications"),
        ("apps-replay-studio", "NEXUS Replay Studio", "src/apps/replay-studio", "Applications"),
        ("services-master-server", "KONGOR Master Server", "src/services/master-server", "Microservices"),
        ("services-chat-server", "TRANSMUTANSTEIN TCP Chat", "src/services/chat-server", "Microservices"),
        ("services-web-api", "ZORGATH Web Portal API", "src/services/web-api", "Microservices"),
        ("services-web-ui", "DAWNBRINGER Web Portal UI", "src/services/web-ui", "Microservices"),
        ("services-aspire-host", "ASPIRE Microservice Host", "src/services/aspire-host", "Microservices"),
        ("libs-contracts", "NEXUS Contracts & DTOs", "src/libs/contracts", "Libraries"),
        ("libs-database-context", "MERRICK Database (EF Core)", "src/libs/database-context", "Libraries"),
        ("libs-protocol-core", "Kongor Protocol Core", "src/libs/protocol-core", "Libraries"),
        ("libs-service-defaults", "Aspire Service Defaults", "src/libs/service-defaults", "Libraries"),
        ("libs-source-generators", "Roslyn Source Generators", "src/libs/source-generators", "Libraries"),
        ("extensions-cdn-broker", "CDN Content Broker", "src/extensions/cdn-broker", "Extensions"),
        ("extensions-modding", "HoN S2Z Modding Engine", "src/extensions/modding", "Extensions"),
        ("extensions-replay-renderer", "Replay-to-MP4 Renderer", "src/extensions/replay-renderer", "Extensions"),
        ("extensions-spatial-audio", "Spatial Audio Extension", "src/extensions/spatial-audio", "Extensions"),
        ("extensions-vulkan-interop", "Vulkan Interop Driver", "src/extensions/vulkan-interop", "Extensions"),
        ("tools-assetdb", "AssetDB Canonical Manifest Tool", "tools/assetdb", "Developer Tools"),
        ("tools-blender", "Blender 4.2+ Addon & Installer", "src/tools/blender", "Developer Tools"),
        ("tools-cinematic", "Automated Teamfight Highlight Clipper", "tools/cinematic", "Developer Tools"),
        ("tools-comfyui", "ComfyUI AI & MCP Server", "src/tools/comfyui", "Developer Tools"),
        ("tools-docgen", "DocFX & SVG Architecture Generator", "tools/docgen", "Developer Tools"),
        ("tools-endpoint-auditor", "Lua/XML SubmitForm Route Auditor", "src/tools/endpoint-auditor", "Developer Tools"),
        ("tools-export", "VFS Parity & Cleanroom Export Tools", "tools/export", "Developer Tools"),
        ("tools-headless-renderer", "Headless K2 Renderer", "src/tools/headless-renderer", "Developer Tools"),
        ("tools-hon-model-tools", "HoN 3D Model & Animation Exporter", "tools/hon-model-tools", "Developer Tools"),
        ("tools-kongor-cli", "Unified Native CLI Router", "src/tools/kongor-cli", "Developer Tools"),
        ("tools-lua-verifier", "Headless NLua Sandbox & Widget Tester", "src/tools/lua-verifier", "Developer Tools"),
        ("tools-mod-cli", "HoN Mod Package Manager", "src/tools/mod-cli", "Developer Tools"),
        ("tools-prebake-tool", "Entity XML & MemoryPack Prebaker", "src/tools/prebake-tool", "Developer Tools"),
        ("tools-spectator-console", "Viewport Streamer & Spectator Console", "tools/spectator-console", "Developer Tools"),
        ("tools-textures", "K2 Texture & Orientation Auditors", "tools/textures", "Developer Tools"),
        ("tools-ui-playground", "K2 UI Visual Playground", "tools/ui-playground", "Developer Tools"),
    ]

    for doc_id, title, rel_dir, cat in components:
        full_dir = os.path.join(REPO_ROOT, rel_dir)
        readme_path = os.path.join(full_dir, "README.md")
        readme_content = read_file(readme_path)
        framework, assembly, desc, packages = get_csproj_info(full_dir)

        body_parts = []
        if readme_content:
            body_parts.append(readme_content)
        else:
            body_parts.append(f"# {title}\n\n> **Category:** `{cat}` | **Directory:** `{rel_dir}`\n\n{desc}")

        # Append deep symbol details
        comp_symbols = symbol_data["components"].get(doc_id, {})
        classes = comp_symbols.get("classes", [])
        python_syms = comp_symbols.get("python_symbols", [])

        if classes:
            body_parts.append("\n\n---\n## 🏛️ Deep Class & Method XML Documentation")
            body_parts.append(f"Auto-introspected **{len(classes)} types** with method signatures and parameter descriptions:\n")

            for cls in classes:
                sum_text = f" — *{cls['summary']}*" if cls['summary'] else ""
                body_parts.append(f"### `{cls['kind']}` **{cls['name']}**{sum_text}")
                body_parts.append(f"* **File:** [`{cls['file']}#L{cls['line']}`](file:///{os.path.join(REPO_ROOT, cls['file']).replace('\\', '/')})")
                if cls['base_types']:
                    body_parts.append(f"* **Implements / Inherits:** `{cls['base_types']}`")

                if cls.get("methods"):
                    body_parts.append("\n#### Methods & Signatures")
                    for m in cls["methods"]:
                        m_sum = f" — *{m['summary']}*" if m['summary'] else ""
                        body_parts.append(f"* `L{m['line']}` **`{m['signature']}`**{m_sum}")
                        if m.get("parameters"):
                            for p in m["parameters"]:
                                p_desc = p.get("description") or p.get("doc") or ""
                                p_name = p.get("name", "param")
                                if p_desc:
                                    body_parts.append(f"  * `param {p_name}`: {p_desc}")
                        if m.get("returns_doc"):
                            body_parts.append(f"  * `returns`: {m['returns_doc']}")

                if cls.get("properties"):
                    body_parts.append("\n#### Properties")
                    for p in cls["properties"]:
                        p_sum = f" — *{p['summary']}*" if p['summary'] else ""
                        body_parts.append(f"* **`{p['type']} {p['name']}`**{p_sum}")

                body_parts.append("")

        if python_syms:
            body_parts.append("\n\n---\n## 🐍 Python Functions & Module Documentation")
            for py in python_syms:
                doc = f" — *{py['summary']}*" if py['summary'] else ""
                sig = py.get("signature", py['name'])
                body_parts.append(f"* [`{py['file']}#L{py['line']}`](file:///{os.path.join(REPO_ROOT, py['file']).replace('\\', '/')}) **`{sig}`**{doc}")
            body_parts.append("")

        body_parts.append(f"\n\n---\n## ⚙️ Technical Metadata\n* **Directory Path:** `{rel_dir}`\n* **Assembly / Package:** `{assembly}` (`{framework}`)")
        if packages:
            body_parts.append("\n### 📦 Package Dependencies\n" + "\n".join([f"* `{p}`" for p in packages]))

        articles[doc_id] = {
            "id": doc_id,
            "title": title,
            "category": cat,
            "rel_path": rel_dir,
            "framework": framework,
            "packages": packages,
            "content": "\n".join(body_parts),
            "classes": [c["name"] for c in classes]
        }

    articles_json = json.dumps(articles)
    symbols_json = json.dumps(symbol_data["all_symbols"])

    html = f"""<!DOCTYPE html>
<html lang="en" class="dark">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>ProjectKongor Developer Documentation Hub & Ask Kongor AI</title>
    <!-- Tailwind CSS CDN -->
    <script src="https://cdn.tailwindcss.com"></script>
    <!-- Marked.js Markdown Parser CDN -->
    <script src="https://cdn.jsdelivr.net/npm/marked/marked.min.js"></script>
    <script>
        tailwind.config = {{
            darkMode: 'class',
            theme: {{
                extend: {{
                    colors: {{
                        brand: {{
                            400: '#c084fc',
                            500: '#a855f7',
                            600: '#9333ea',
                            900: '#581c87',
                            950: '#2e1065'
                        }}
                    }}
                }}
            }}
        }}
    </script>
    <style>
        body {{ background-color: #0b0f19; color: #e2e8f0; font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif; }}
        .glass-panel {{ background: rgba(17, 24, 39, 0.88); backdrop-filter: blur(16px); border: 1px solid rgba(255, 255, 255, 0.08); }}
        .glow-purple {{ box-shadow: 0 0 35px -5px rgba(168, 85, 247, 0.35); }}
        .glow-ai {{ box-shadow: 0 0 45px -5px rgba(147, 51, 234, 0.5); }}
        
        /* Markdown Article Styling */
        .markdown-body {{ line-height: 1.75; font-size: 0.95rem; color: #cbd5e1; }}
        .markdown-body h1 {{ font-size: 2rem; font-weight: 900; color: #f8fafc; margin-top: 1.5rem; margin-bottom: 1rem; border-bottom: 1px solid #334155; padding-bottom: 0.5rem; }}
        .markdown-body h2 {{ font-size: 1.45rem; font-weight: 800; color: #f1f5f9; margin-top: 1.75rem; margin-bottom: 0.75rem; border-bottom: 1px solid #1e293b; padding-bottom: 0.35rem; }}
        .markdown-body h3 {{ font-size: 1.2rem; font-weight: 700; color: #e2e8f0; margin-top: 1.25rem; margin-bottom: 0.5rem; }}
        .markdown-body h4 {{ font-size: 1.05rem; font-weight: 700; color: #c084fc; margin-top: 1rem; margin-bottom: 0.4rem; }}
        .markdown-body p {{ margin-bottom: 1.1rem; }}
        .markdown-body ul, .markdown-body ol {{ margin-bottom: 1.1rem; padding-left: 1.75rem; list-style-type: disc; }}
        .markdown-body li {{ margin-bottom: 0.35rem; }}
        .markdown-body code {{ background-color: #1e293b; color: #c084fc; padding: 0.2rem 0.45rem; border-radius: 0.375rem; font-size: 0.88em; font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace; }}
        .markdown-body pre {{ background-color: #030712; border: 1px solid #1e293b; border-radius: 0.75rem; padding: 1.25rem; margin-bottom: 1.5rem; overflow-x: auto; }}
        .markdown-body pre code {{ background-color: transparent; color: #e2e8f0; padding: 0; font-size: 0.85rem; }}
        .markdown-body table {{ width: 100%; border-collapse: collapse; margin-bottom: 1.5rem; font-size: 0.85rem; }}
        .markdown-body th {{ background-color: #1e293b; color: #f8fafc; font-weight: 700; text-align: left; padding: 0.65rem 0.85rem; border: 1px solid #334155; }}
        .markdown-body td {{ padding: 0.6rem 0.85rem; border: 1px solid #334155; }}
        .markdown-body tr:nth-child(even) {{ background-color: rgba(30, 41, 59, 0.4); }}
        .markdown-body blockquote {{ border-left: 4px solid #a855f7; padding-left: 1rem; margin-left: 0; margin-bottom: 1.25rem; color: #94a3b8; background-color: rgba(168, 85, 247, 0.05); padding-top: 0.75rem; padding-bottom: 0.75rem; border-radius: 0 0.5rem 0.5rem 0; }}
        .markdown-body a {{ color: #c084fc; text-decoration: underline; font-weight: 600; }}
        .markdown-body hr {{ border-color: #1e293b; margin: 2rem 0; }}
        .markdown-body img {{ max-width: 100%; border-radius: 0.75rem; border: 1px solid #334155; margin: 1.25rem 0; }}
    </style>
</head>
<body class="min-h-screen flex flex-col antialiased">
    <!-- Top Header -->
    <header class="glass-panel sticky top-0 z-50 border-b border-slate-800">
        <div class="w-full px-4 sm:px-6 lg:px-8 py-3 flex items-center justify-between">
            <div class="flex items-center gap-3">
                <span class="text-2xl">🦍</span>
                <a href="#/overview" onclick="loadArticle('overview')" class="text-xl font-black bg-clip-text text-transparent bg-gradient-to-r from-purple-400 via-pink-400 to-amber-400">
                    PROJECT KONGOR
                </a>
                <span class="text-xs font-bold px-2.5 py-0.5 rounded-full bg-purple-500/20 text-purple-300 border border-purple-500/30 ml-2 hidden sm:inline">
                    DEVELOPER DOCS &amp; AI
                </span>
            </div>
            <div class="flex items-center gap-3">
                <!-- AI Assistant Trigger Button -->
                <button onclick="toggleAiDrawer(true)" class="px-3.5 py-1.5 rounded-xl bg-gradient-to-r from-purple-600 to-indigo-600 hover:from-purple-500 hover:to-indigo-500 text-white font-bold text-xs flex items-center gap-2 shadow-lg shadow-purple-600/30 transition-all">
                    <span>🤖</span>
                    <span>Ask Kongor AI</span>
                    <span class="px-1.5 py-0.2 rounded bg-purple-900/60 text-[10px] border border-purple-400/40 hidden md:inline">Ctrl + /</span>
                </button>
                <div class="relative w-60 sm:w-80">
                    <input type="text" id="docSearchInput" placeholder="Search guides, classes, methods... (Ctrl+K)"
                           class="w-full px-3.5 py-1.5 pl-9 rounded-xl bg-slate-900/90 border border-slate-700 text-xs text-white placeholder-slate-400 focus:outline-none focus:border-purple-500 focus:ring-1 focus:ring-purple-500 shadow-inner">
                    <span class="absolute left-3 top-2 text-slate-400 text-xs">🔍</span>
                </div>
                <a href="http://localhost:5200" target="_blank" class="text-xs font-bold text-slate-300 hover:text-white px-3 py-1.5 rounded-xl bg-slate-800 border border-slate-700 hidden lg:inline transition-all">
                    Web Portal ↗
                </a>
            </div>
        </div>
    </header>

    <!-- Main Viewport (Sidebar + Article Body) -->
    <div class="flex-grow flex w-full max-w-[1920px] mx-auto overflow-hidden relative">
        <!-- Sidebar Navigation -->
        <aside id="sidebar" class="w-80 flex-shrink-0 bg-slate-950/95 border-r border-slate-800/80 flex flex-col h-[calc(100vh-61px)] sticky top-[61px] overflow-y-auto p-4 space-y-6">
            <!-- Section 1: Getting Started -->
            <div>
                <h4 class="text-[11px] font-black tracking-wider text-slate-400 uppercase mb-2 px-2">🚀 Getting Started</h4>
                <div class="space-y-0.5">
                    <button onclick="loadArticle('overview')" class="nav-btn w-full text-left px-3 py-2 rounded-xl text-xs font-bold text-slate-300 hover:bg-slate-900 hover:text-white transition-all flex items-center gap-2" data-id="overview">
                        <span>📖</span>
                        <span>Project Overview</span>
                    </button>
                    <button onclick="loadArticle('cli-guide')" class="nav-btn w-full text-left px-3 py-2 rounded-xl text-xs font-bold text-slate-300 hover:bg-slate-900 hover:text-white transition-all flex items-center gap-2" data-id="cli-guide">
                        <span>💻</span>
                        <span>Unified CLI Guide</span>
                    </button>
                    <button onclick="loadArticle('architecture')" class="nav-btn w-full text-left px-3 py-2 rounded-xl text-xs font-bold text-slate-300 hover:bg-slate-900 hover:text-white transition-all flex items-center gap-2" data-id="architecture">
                        <span>🗺️</span>
                        <span>Ecosystem Architecture</span>
                    </button>
                    <button onclick="loadArticle('master-readme')" class="nav-btn w-full text-left px-3 py-2 rounded-xl text-xs font-bold text-slate-300 hover:bg-slate-900 hover:text-white transition-all flex items-center gap-2" data-id="master-readme">
                        <span>📜</span>
                        <span>Master README</span>
                    </button>
                </div>
            </div>

            <!-- Section 2: Applications -->
            <div>
                <h4 class="text-[11px] font-black tracking-wider text-blue-400 uppercase mb-2 px-2">📱 Applications (3)</h4>
                <div class="space-y-0.5" id="nav-apps"></div>
            </div>

            <!-- Section 3: Microservices -->
            <div>
                <h4 class="text-[11px] font-black tracking-wider text-emerald-400 uppercase mb-2 px-2">☁️ Microservices (6)</h4>
                <div class="space-y-0.5" id="nav-services"></div>
            </div>

            <!-- Section 4: Developer Tools -->
            <div>
                <h4 class="text-[11px] font-black tracking-wider text-amber-400 uppercase mb-2 px-2">🛠️ Developer Tools (15)</h4>
                <div class="space-y-0.5" id="nav-tools"></div>
            </div>

            <!-- Section 5: Libraries -->
            <div>
                <h4 class="text-[11px] font-black tracking-wider text-purple-400 uppercase mb-2 px-2">💾 Core Libraries (4)</h4>
                <div class="space-y-0.5" id="nav-libs"></div>
            </div>
        </aside>

        <!-- Main Article Container -->
        <main class="flex-grow p-6 sm:p-10 lg:p-12 overflow-y-auto max-w-5xl">
            <!-- Article Metadata Banner -->
            <div id="articleMeta" class="mb-6 flex flex-wrap items-center gap-3"></div>

            <!-- Full Rendered Article -->
            <article id="articleContent" class="markdown-body glass-panel rounded-3xl p-8 sm:p-12 border border-slate-800/80 shadow-2xl">
            </article>
        </main>

        <!-- Floating "Ask Kongor AI" Drawer -->
        <div id="aiDrawer" class="fixed right-0 top-[61px] bottom-0 w-full sm:w-[500px] bg-slate-950/95 border-l border-slate-800 z-40 flex flex-col transform translate-x-full transition-transform duration-300 shadow-2xl glass-panel glow-ai">
            <!-- AI Header -->
            <div class="p-4 border-b border-slate-800 flex items-center justify-between bg-slate-900/60">
                <div class="flex items-center gap-2.5">
                    <span class="text-xl">🤖</span>
                    <div>
                        <h3 class="text-sm font-black text-white">Ask Kongor AI Assistant</h3>
                        <p class="text-[10px] text-purple-300">Zero-API-Key • Free &amp; Offline Codebase Q&amp;A</p>
                    </div>
                </div>
                <button onclick="toggleAiDrawer(false)" class="text-slate-400 hover:text-white p-1 rounded-lg hover:bg-slate-800">
                    ✕
                </button>
            </div>

            <!-- Suggestion Pills -->
            <div class="p-3 border-b border-slate-800/80 bg-slate-950/80 flex flex-wrap gap-1.5 text-[11px]">
                <button onclick="askPrompt('Where is the 1000 FPS binary patch applied in WILLOWMAKER?')" class="px-2.5 py-1 rounded-lg bg-slate-900 hover:bg-purple-900/50 text-slate-300 hover:text-purple-200 border border-slate-800 transition-all">
                    🎯 1000 FPS Patch
                </button>
                <button onclick="askPrompt('How does the SRP-6a cryptographic auth handshake work in Master Server?')" class="px-2.5 py-1 rounded-lg bg-slate-900 hover:bg-purple-900/50 text-slate-300 hover:text-purple-200 border border-slate-800 transition-all">
                    🔐 SRP-6a Auth
                </button>
                <button onclick="askPrompt('How do I export Empath 3D model and animation clips to Blender?')" class="px-2.5 py-1 rounded-lg bg-slate-900 hover:bg-purple-900/50 text-slate-300 hover:text-purple-200 border border-slate-800 transition-all">
                    🎨 Blender Exporter
                </button>
                <button onclick="askPrompt('How does COMPEL sandbox match slaves using Win32 Job Objects?')" class="px-2.5 py-1 rounded-lg bg-slate-900 hover:bg-purple-900/50 text-slate-300 hover:text-purple-200 border border-slate-800 transition-all">
                    🛡️ COMPEL Sandboxing
                </button>
                <button onclick="askPrompt('What CLI arguments does the Replay-to-MP4 Renderer accept?')" class="px-2.5 py-1 rounded-lg bg-slate-900 hover:bg-purple-900/50 text-slate-300 hover:text-purple-200 border border-slate-800 transition-all">
                    🎬 Replay Renderer Flags
                </button>
            </div>

            <!-- Chat History Messages -->
            <div id="aiChatHistory" class="flex-grow p-4 overflow-y-auto space-y-4 text-xs">
                <div class="flex gap-3 items-start">
                    <span class="text-base p-1.5 rounded-xl bg-purple-950/80 border border-purple-800/60">🤖</span>
                    <div class="glass-panel p-3.5 rounded-2xl border border-slate-800 text-slate-300 leading-relaxed space-y-2">
                        <p><strong>Welcome to the Kongor Codebase Assistant!</strong></p>
                        <p>I have indexed all <strong>{symbol_data['symbol_count']} classes</strong>, <strong>{symbol_data['method_count']} methods</strong>, and <strong>{symbol_data['doc_comment_count']} XML doc comments</strong> across the entire solution.</p>
                        <p>Ask me anything about architecture, where methods live, how parameters work, or CLI commands!</p>
                    </div>
                </div>
            </div>

            <!-- Chat Input Area -->
            <div class="p-3.5 border-t border-slate-800 bg-slate-900/90">
                <form id="aiChatForm" onsubmit="handleAiSubmit(event)" class="flex gap-2">
                    <input type="text" id="aiInput" placeholder="Ask a question about the code or documentation..."
                           class="flex-grow px-3.5 py-2.5 rounded-xl bg-slate-950 border border-slate-700 text-xs text-white placeholder-slate-400 focus:outline-none focus:border-purple-500 focus:ring-1 focus:ring-purple-500 shadow-inner">
                    <button type="submit" class="px-4 py-2.5 rounded-xl bg-purple-600 hover:bg-purple-500 text-white font-bold text-xs transition-all shadow-md shadow-purple-600/30">
                        Send
                    </button>
                </form>
            </div>
        </div>
    </div>

    <!-- Floating AI Bubble (Bottom Right) -->
    <button onclick="toggleAiDrawer(true)" id="aiFloatingBtn" class="fixed bottom-6 right-6 px-4 py-3 rounded-full bg-gradient-to-r from-purple-600 to-indigo-600 hover:from-purple-500 hover:to-indigo-500 text-white font-bold text-xs flex items-center gap-2.5 shadow-2xl shadow-purple-600/50 border border-purple-400/40 z-30 transition-all transform hover:scale-105">
        <span class="text-base">🤖</span>
        <span>Ask Kongor AI</span>
    </button>

    <script>
        const articles = {articles_json};
        const allSymbols = {symbols_json};
        let currentArticleId = 'overview';
        let isAiDrawerOpen = false;

        function buildSidebar() {{
            const appsContainer = document.getElementById('nav-apps');
            const servicesContainer = document.getElementById('nav-services');
            const toolsContainer = document.getElementById('nav-tools');
            const libsContainer = document.getElementById('nav-libs');

            Object.values(articles).forEach(art => {{
                if (art.category === 'Getting Started') return;

                const btn = document.createElement('button');
                btn.className = 'nav-btn w-full text-left px-3 py-1.5 rounded-xl text-xs text-slate-300 hover:bg-slate-900 hover:text-white transition-all flex items-center justify-between';
                btn.setAttribute('data-id', art.id);
                btn.onclick = () => loadArticle(art.id);

                const icon = art.category === 'Applications' ? '🚀' :
                    art.category === 'Microservices' ? '⚡' :
                    art.category === 'Developer Tools' ? '🔧' : '📦';

                btn.innerHTML = `<span class="truncate font-semibold">${{icon}} ${{art.title}}</span><span class="text-[10px] text-slate-500 font-mono ml-2 flex-shrink-0">${{art.framework.split(' ')[0]}}</span>`;

                if (art.category === 'Applications') appsContainer.appendChild(btn);
                else if (art.category === 'Microservices') servicesContainer.appendChild(btn);
                else if (art.category === 'Developer Tools') toolsContainer.appendChild(btn);
                else if (art.category === 'Libraries') libsContainer.appendChild(btn);
            }});
        }}

        function loadArticle(id) {{
            const art = articles[id];
            if (!art) return;

            currentArticleId = id;
            window.location.hash = '/' + id;

            // Highlight active button in sidebar
            document.querySelectorAll('.nav-btn').forEach(btn => {{
                if (btn.getAttribute('data-id') === id) {{
                    btn.classList.add('bg-purple-600', 'text-white', 'font-bold');
                    btn.classList.remove('text-slate-300', 'hover:bg-slate-900');
                    btn.scrollIntoView({{ block: 'nearest' }});
                }} else {{
                    btn.classList.remove('bg-purple-600', 'text-white', 'font-bold');
                    btn.classList.add('text-slate-300', 'hover:bg-slate-900');
                }}
            }});

            // Render Meta Bar
            const metaContainer = document.getElementById('articleMeta');
            const badgeColor = art.category === 'Microservices' ? 'bg-emerald-500/20 text-emerald-300 border-emerald-500/30' :
                art.category === 'Applications' ? 'bg-blue-500/20 text-blue-300 border-blue-500/30' :
                art.category === 'Developer Tools' ? 'bg-amber-500/20 text-amber-300 border-amber-500/30' :
                'bg-purple-500/20 text-purple-300 border-purple-500/30';

            metaContainer.innerHTML = `
                <span class="text-xs font-black px-3 py-1 rounded-full border ${{badgeColor}} uppercase tracking-wider">${{art.category}}</span>
                <span class="text-xs font-mono text-slate-400 bg-slate-900 px-3 py-1 rounded-xl border border-slate-800">📁 ${{art.rel_path}}</span>
                <span class="text-xs font-mono text-purple-300 bg-purple-950/60 px-3 py-1 rounded-xl border border-purple-800/60">${{art.framework}}</span>
            `;

            // Parse Markdown and Render
            const contentContainer = document.getElementById('articleContent');
            contentContainer.innerHTML = marked.parse(art.content);
            window.scrollTo({{ top: 0, behavior: 'smooth' }});
        }}

        // AI Drawer Controls
        function toggleAiDrawer(open) {{
            const drawer = document.getElementById('aiDrawer');
            const floatingBtn = document.getElementById('aiFloatingBtn');
            isAiDrawerOpen = open;
            if (open) {{
                drawer.classList.remove('translate-x-full');
                floatingBtn.classList.add('hidden');
                setTimeout(() => document.getElementById('aiInput').focus(), 150);
            }} else {{
                drawer.classList.add('translate-x-full');
                floatingBtn.classList.remove('hidden');
            }}
        }}

        function askPrompt(text) {{
            toggleAiDrawer(true);
            document.getElementById('aiInput').value = text;
            handleAiSubmit(new Event('submit'));
        }}

        // In-Browser Semantic RAG Knowledge Retrieval Engine (Live /api/ask + Offline Fallback)
        async function handleAiSubmit(e) {{
            e.preventDefault();
            const input = document.getElementById('aiInput');
            const question = input.value.trim();
            if (!question) return;

            input.value = '';
            appendUserMessage(question);

            // Show typing indicator
            const typingId = appendTypingIndicator();

            try {{
                const res = await fetch('/api/ask', {{
                    method: 'POST',
                    headers: {{ 'Content-Type': 'application/json' }},
                    body: JSON.stringify({{ query: question }})
                }});
                if (res.ok) {{
                    const data = await res.json();
                    removeTypingIndicator(typingId);
                    appendAiMessage(data.answer || synthesizeAnswer(question));
                    return;
                }}
            }} catch (err) {{
                console.warn('Backend /api/ask offline, using client-side RAG fallback:', err);
            }}

            setTimeout(() => {{
                const answer = synthesizeAnswer(question);
                removeTypingIndicator(typingId);
                appendAiMessage(answer);
            }}, 200);
        }}

        function appendUserMessage(text) {{
            const history = document.getElementById('aiChatHistory');
            const div = document.createElement('div');
            div.className = 'flex gap-3 items-start justify-end';
            div.innerHTML = `
                <div class="bg-purple-600 text-white p-3 rounded-2xl text-xs max-w-[85%] leading-relaxed shadow-md">
                    ${{escapeHtml(text)}}
                </div>
                <span class="text-base p-1.5 rounded-xl bg-slate-800">👤</span>
            `;
            history.appendChild(div);
            history.scrollTop = history.scrollHeight;
        }}

        function appendTypingIndicator() {{
            const history = document.getElementById('aiChatHistory');
            const id = 'typing-' + Date.now();
            const div = document.createElement('div');
            div.id = id;
            div.className = 'flex gap-3 items-start';
            div.innerHTML = `
                <span class="text-base p-1.5 rounded-xl bg-purple-950/80 border border-purple-800/60">🤖</span>
                <div class="glass-panel p-3 rounded-2xl border border-slate-800 text-slate-400 text-xs flex items-center gap-2">
                    <span class="animate-pulse">Analyzing codebase symbols &amp; XML comments...</span>
                </div>
            `;
            history.appendChild(div);
            history.scrollTop = history.scrollHeight;
            return id;
        }}

        function removeTypingIndicator(id) {{
            const el = document.getElementById(id);
            if (el) el.remove();
        }}

        function renderMarkdownSafely(text) {{
            const clean = text.replace(/\\u001b\\[[0-9;]*m/g, '').replace(/\\x1b\\[[0-9;]*m/g, '');
            if (typeof marked !== 'undefined' && marked && typeof marked.parse === 'function') {{
                try {{
                    return marked.parse(clean);
                }} catch (e) {{
                    console.error('Marked parse error:', e);
                }}
            }}
            // Built-in Lightweight Markdown Formatter
            return clean
                .replace(/^### (.*$)/gim, '<h3 class="text-sm font-bold text-purple-300 mt-2">$1</h3>')
                .replace(/^## (.*$)/gim, '<h2 class="text-base font-bold text-purple-200 mt-3">$1</h2>')
                .replace(/^# (.*$)/gim, '<h1 class="text-lg font-bold text-white mt-3">$1</h1>')
                .replace(/\\*\\*(.*?)\\*\\*/gim, '<strong class="text-white font-semibold">$1</strong>')
                .replace(/`([^`]+)`/gim, '<code class="bg-slate-900/90 text-purple-300 px-1 py-0.5 rounded text-[11px]">$1</code>')
                .replace(/^\\s*\\*\\s+(.*$)/gim, '<li class="ml-4 list-disc">$1</li>')
                .replace(/\\n/gim, '<br>');
        }}

        function appendAiMessage(markdownText) {{
            const history = document.getElementById('aiChatHistory');
            const div = document.createElement('div');
            div.className = 'flex gap-3 items-start';
            div.innerHTML = `
                <span class="text-base p-1.5 rounded-xl bg-purple-950/80 border border-purple-800/60">🤖</span>
                <div class="glass-panel p-3.5 rounded-2xl border border-slate-800 text-slate-300 leading-relaxed text-xs max-w-[90%] markdown-body space-y-2">
                    ${{renderMarkdownSafely(markdownText)}}
                </div>
            `;
            history.appendChild(div);
            history.scrollTop = history.scrollHeight;
        }}

        function escapeHtml(str) {{
            return str.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
        }}

        // Semantic Query Matcher & Offline Synthesizer
        function synthesizeAnswer(query) {{
            const q = query.toLowerCase();
            const terms = q.split(/\\s+/).filter(t => t.length > 2);

            // 1. Specialized Knowledge Direct Answers
            if (q.includes('discord') || q.includes('rich presence') || q.includes('rpc') || q.includes('presence')) {{
                return `### 🎮 Discord Rich Presence in WILLOWMAKER\\n\\nImplemented in **\`libs/cdn-broker/src/Services/DiscordPresenceService.cs\`**:\\n\\n* **Discord RPC Client**: Connects via Named Pipes to Discord desktop using Application ID **\`1003760104199422052\`**.\\n* **Hero Name Resolution**: \`ResolveHero()\` maps internal slugs (\`Hero_Devourer\`, \`Hero_Rocky\`) to in-game display names (*Devourer*, *Pebbles*) and portrait asset keys.\\n* **Real-Time SignalR**: Subscribes to chat server (\`DiscordPresencePublisherService.cs\`) and Redis channels (\`DiscordPresenceRedisSubscriber.cs\`) to broadcast active game modes, map status, and match duration.\\n\\n📄 **Source Link**: [\`libs/cdn-broker/src/Services/DiscordPresenceService.cs\`](file:///{REPO_ROOT.replace('\\\\', '/')}/libs/cdn-broker/src/Services/DiscordPresenceService.cs)`;
            }}

            if (q.includes('1000 fps') || q.includes('fps patch') || q.includes('frame rate') || q.includes('patch')) {{
                return `### ⚡ 1000 FPS Binary Patcher in WILLOWMAKER\\n\\nThe 1000 FPS frame rate patch is implemented in **\`apps/willowmaker/src/Services/EnginePatchService.cs\`**:\\n\\n* **Mechanism**: It replaces the IEEE-754 32-bit float \`250.0f\` (\`00 00 7A 43\`) with \`1000.0f\` (\`00 00 7A 44\`) at offset **\`0xFB416C\`** in \`k2_x64.dll\`.\\n* **Host Throttle Suppression**: Replaces the \`jl\` branch at \`0x8B72A8\` in \`CHost::Execute\` with \`NOP NOP\` (\`90 90\`) to eliminate artificial sleep cycles.\\n\\n📄 **Source Link**: [\`apps/willowmaker/src/Services/EnginePatchService.cs\`](file:///{REPO_ROOT.replace('\\\\', '/')}/apps/willowmaker/src/Services/EnginePatchService.cs)`;
            }}

            if (q.includes('srp') || q.includes('auth') || q.includes('password') || q.includes('handshake')) {{
                return `### 🔐 SRP-6a Cryptographic Authentication\\n\\nImplemented in **\`services/master-server/src/Authentication/SrpAuthHandler.cs\`** (Port 55555):\\n\\n* **Zero-Knowledge Handshake**: Generates 256-bit ephemeral keys (A, B), verifies the cryptographic salt s and client proof M1, ensuring passwords never traverse the network in plaintext.\\n* **Database Table**: Mapped in \`libs/database/src/Entities/Account.cs\` with \`SrpVerifier\` and \`SrpSalt\` columns.\\n\\n📄 **Source Link**: [\`services/master-server/src/Authentication/SrpAuthHandler.cs\`](file:///{REPO_ROOT.replace('\\\\', '/')}/services/master-server/src/Authentication/SrpAuthHandler.cs)`;
            }}

            if (q.includes('blender') || q.includes('model') || q.includes('empath') || q.includes('3d') || q.includes('smdl')) {{
                return `### 🎨 HoN 3D Model & Blender Export Tooling\\n\\nTo export hero 3D models and animations to Blender 4.2+:\\n\\n* **Export Hero**: \`kongor model export <hero>\` (e.g. \`kongor model export "thriller rhapsody"\`)\\n* **List Skins**: \`kongor model list <hero>\`\\n* **Blender Setup**: \`kongor install_blender\`\\n* **Source**: \`tools/blender/io_scene_hon/\` native Blender addon.`;
            }}

            if (q.includes('compel') || q.includes('sandbox') || q.includes('job object') || q.includes('timer') || q.includes('host')) {{
                return `### 🛡️ COMPEL Dedicated Server Fleet Manager\\n\\n* **Win32 Job Objects**: Spawns HoN match slaves inside memory-isolated Windows Job Objects with CPU hard limits (\`apps/compel/src/Process/Win32JobObject.cs\`).\\n* **1.0ms Multimedia Timer**: Uses \`timeBeginPeriod(1)\` in \`HighPrecisionTimer.cs\` to lock server tick pacing with 0ms jitter.\\n* **Command**: Run \`kongor host\`.`;
            }}

            if (q.includes('doctor') || q.includes('corrupt') || q.includes('health') || q.includes('check')) {{
                return `### 🩺 KONGOR DOCTOR — Diagnostics & Integrity\\n\\n* **Command**: Run \`kongor doctor\` to verify ecosystem ports, file integrity, and dependencies.\\n* **LocationGuard**: Prevents accidental client execution in unsafe directories (\`libs/cdn-broker/src/Services/LocationGuard.cs\`).\\n* **ContentBroker**: Computes streaming SHA-256 hashes against CDN manifest (\`libs/cdn-broker/src/Services/ContentBroker.cs\`).`;
            }}

            if (q.includes('build') || q.includes('compile') || q.includes('rebuild') || q.includes('dotnet build')) {{
                return `### 🔨 KONGOR BUILD — Multi-Target Build Pipeline\\n\\n* **Build Everything (Debug + Release)**: \`kongor build\`\\n* **Release Only**: \`kongor build -c Release\`\\n* **Debug Only**: \`kongor build -c Debug\`\\n* **Target Categories**: \`kongor build apps -c Release\`, \`kongor build services -c Release\`, \`kongor build libs -c Release\`, \`kongor build tools -c Release\`\\n* **Clean & Restore**: \`kongor build --clean --restore\`\\n\\n📄 **Script**: [\`scripts/build.ps1\`](file:///{REPO_ROOT.replace('\\\\', '/')}/scripts/build.ps1)`;
            }}

            if (q.includes('tell me about this app') || q.includes('what is this app') || q.includes('what is projectkongor') || q.includes('overview') || q.includes('about')) {{
                return `### 🏛️ PROJECT KONGOR: COMPLETE ARCHITECTURE & ECOSYSTEM OVERVIEW\\n\\nProjectKongor is an open-source .NET 10 & Vulkan 1.3 ecosystem for Heroes of Newerth (HoN):\\n\\n1. **WILLOWMAKER** (\`apps/willowmaker/\`): Modern Avalonia launcher with DXVK Vulkan 1.3, 1000 FPS binary patch, Discord RPC, and CDN sync (\`kongor play\`).\\n2. **COMPEL** (\`apps/compel/\`): Dedicated server supervisor with Win32 Job Object memory sandboxes and 1.0ms timer pacing (\`kongor host\`).\\n3. **TRANSMUTANSTEIN** (\`services/\`): Microservices fleet with SRP-6a authentication, SignalR presence, zero-allocation telemetry, and replay rendering (\`kongor start\`).\\n4. **3D Asset Tools** (\`tools/blender/io_scene_hon/\`): Native Blender 4.2+ addon and glTF exporter across all 139+ heroes and 280+ skins (\`kongor model export <hero>\`).\\n5. **Diagnostics & Health** (\`libs/cdn-broker/\`): CDN manifest SHA-256 verification and port scanning (\`kongor doctor\`).`;
            }}

            // 2. Score and Rank Symbols from Codebase Database
            const scoredSymbols = allSymbols.map(sym => {{
                let score = 0;
                const name = (sym.name || '').toLowerCase();
                const sum = (sym.summary || '').toLowerCase();
                const file = (sym.file || '').toLowerCase();
                const cls = (sym.class_name || '').toLowerCase();

                terms.forEach(t => {{
                    if (name.includes(t)) score += 10;
                    if (cls.includes(t)) score += 8;
                    if (sum.includes(t)) score += 5;
                    if (file.includes(t)) score += 3;
                }});

                return {{ sym, score }};
            }}).filter(item => item.score > 0).sort((a, b) => b.score - a.score);

            if (scoredSymbols.length > 0) {{
                const topMatches = scoredSymbols.slice(0, 5);
                let response = `Found **${{scoredSymbols.length}} relevant symbols** matching "${{escapeHtml(query)}}":\\n\\n`;
                topMatches.forEach(({{ sym }}) => {{
                    const isMethod = sym.type === 'method';
                    const title = isMethod ? `${{sym.return_type}} ${{sym.class_name}}.${{sym.name}}()` : `${{sym.type}} ${{sym.name}}`;
                    const doc = sym.summary ? ` — *${{sym.summary}}*` : '';
                    response += `* \\`${{title}}\\`${{doc}}\\n  📁 [\\`${{sym.file}}#L${{sym.line}}\\`](file:///${{REPO_ROOT.replace(/\\\\/g, '/')}}/${{sym.file}})\\n`;
                }});
                return response;
            }}

            return `I searched across **${{allSymbols.length}} indexed symbols and doc comments**, but didn't find an exact match for "${{escapeHtml(query)}}".\\n\\n💡 **Try asking about**:\\n* *"How does WILLOWMAKER send Discord Rich Presence data?"*\\n* *"Where is the 1000 FPS patch applied?"*\\n* *"How does SRP-6a auth work?"*\\n* *"How to export Thriller Rhapsody to Blender?"*\\n* *"COMPEL Win32 Job Object sandboxing"*`;
        }}

        // Keyboard Shortcuts (Ctrl+K for search, Ctrl+/ for AI assistant)
        document.addEventListener('keydown', function(e) {{
            if ((e.ctrlKey || e.metaKey) && e.key === 'k') {{
                e.preventDefault();
                document.getElementById('docSearchInput').focus();
            }}
            if ((e.ctrlKey || e.metaKey) && (e.key === '/' || e.key === '?')) {{
                e.preventDefault();
                toggleAiDrawer(!isAiDrawerOpen);
            }}
        }});

        // Universal Search (Filters sidebar & allows instant enter navigation)
        const searchInput = document.getElementById('docSearchInput');
        if (searchInput) {{
            searchInput.addEventListener('input', function(e) {{
                const q = e.target.value.toLowerCase().trim();
                document.querySelectorAll('.nav-btn').forEach(btn => {{
                    const id = btn.getAttribute('data-id');
                    const art = articles[id];
                    if (!art) return;

                    const match = !q || 
                        art.title.toLowerCase().includes(q) || 
                        art.content.toLowerCase().includes(q) ||
                        art.classes.some(c => c.toLowerCase().includes(q)) ||
                        art.rel_path.toLowerCase().includes(q);

                    btn.style.display = match ? 'flex' : 'none';
                }});
            }});

            searchInput.addEventListener('keydown', function(e) {{
                if (e.key === 'Enter') {{
                    const visibleBtn = document.querySelector('.nav-btn:not([style*="display: none"])');
                    if (visibleBtn) {{
                        const id = visibleBtn.getAttribute('data-id');
                        loadArticle(id);
                    }}
                }}
            }});
        }}

        // Initialize Sidebar
        buildSidebar();

        // Check URL Hash on Load
        const hash = window.location.hash.replace('#/', '');
        if (hash && articles[hash]) {{
            loadArticle(hash);
        }} else {{
            loadArticle('overview');
        }}
    </script>
</body>
</html>
"""

    with open(os.path.join(SITE_DIR, "index.html"), "w", encoding="utf-8") as f:
        f.write(html)

    print(f"Documentation portal & Ask Kongor AI generated successfully at {os.path.join(SITE_DIR, 'index.html')} ({len(articles)} articles, {symbol_data['symbol_count']} symbols).")


if __name__ == "__main__":
    build_portal()
