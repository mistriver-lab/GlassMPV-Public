"""Physical integrity tests for pure-ANE GlassMPV iOS project."""

from pathlib import Path
import importlib.util
import plistlib
import re
import sys
import yaml

ROOT = Path(__file__).resolve().parent.parent


def _resolve_swift_test_files() -> list[Path]:
    files = sorted((ROOT / "tests").glob("*.swift"))
    assert any(p.name == "GlassMPVTests.swift" for p in files), "Missing tests/GlassMPVTests.swift"
    return files


def _combined_swift_text(directory: Path) -> str:
    return "\n".join(p.read_text(encoding="utf-8") for p in sorted(directory.rglob("*.swift")))


def test_no_mpv_or_shader_leftovers():
    assert not (ROOT / "Resources" / "Shaders").exists(), "Resources/Shaders should be removed"
    assert not (ROOT / "Sources" / "Engine" / "MPVPlayerCore.swift").exists(), "MPVPlayerCore.swift should be removed"
    assert not (ROOT / "Sources" / "Models" / "ShaderPreset.swift").exists(), "ShaderPreset.swift should be removed"
    assert not (ROOT / "scripts" / "extract_shaders.py").exists(), "extract_shaders.py should be removed"


def test_project_yml_and_github_workflow_valid():
    project_cfg = yaml.safe_load((ROOT / "project.yml").read_text(encoding="utf-8"))
    assert project_cfg["name"] == "GlassMPV"
    assert project_cfg["options"]["deploymentTarget"]["iOS"] == "26.0"
    packages = project_cfg.get("packages", {})
    assert set(packages.keys()) == {"FFmpegKit"}, f"Only FFmpegKit SPM is permitted in Phase 2B, got {set(packages.keys())}"
    assert "kingslay/FFmpegKit" in packages["FFmpegKit"]["url"]

    target_cfg = project_cfg["targets"]["GlassMPV"]
    deps = target_cfg.get("dependencies", [])
    assert deps == [{"package": "FFmpegKit", "product": "FFmpegKit"}], f"Unexpected GlassMPV dependencies: {deps}"
    assert "resources" not in target_cfg
    assert "info" not in target_cfg
    assert target_cfg["settings"]["base"]["SWIFT_VERSION"] == "6.0"
    assert target_cfg["settings"]["base"]["MTL_FAST_MATH"] in (False, "NO", "false")
    assert target_cfg["settings"]["base"]["INFOPLIST_FILE"] == "Sources/Info.plist"
    assert target_cfg["settings"]["base"]["GENERATE_INFOPLIST_FILE"] in (False, "NO")
    assert target_cfg["settings"]["base"]["ASSETCATALOG_COMPILER_APPICON_NAME"] == "AppIcon"
    assert "GlassMPVTests" in target_cfg.get("scheme", {}).get("testTargets", [])

    assert not any(
        isinstance(s, dict) and "Shaders" in str(s.get("path", ""))
        for s in target_cfg["sources"]
    ), "Shaders source entry should be removed"
    assert any(isinstance(s, dict) and s.get("path") == "Resources/Assets.xcassets" for s in target_cfg["sources"])

    test_target = project_cfg["targets"].get("GlassMPVTests")
    assert test_target is not None, "Missing GlassMPVTests target in project.yml"
    assert test_target["type"] == "bundle.unit-test"
    assert any(isinstance(dep, dict) and dep.get("target") == "GlassMPV" for dep in test_target["dependencies"])

    workflow_raw = (ROOT / ".github" / "workflows" / "build-ios.yml").read_text(encoding="utf-8")
    assert "MPVUI" not in workflow_raw
    assert "Shaders" not in workflow_raw
    workflow = yaml.safe_load(workflow_raw)
    assert list(workflow["jobs"].keys()) == ["build-and-test-ios"]
    assert "actions/checkout@v6" in workflow_raw
    assert "actions/cache@v5" in workflow_raw
    assert "actions/upload-artifact@v6" in workflow_raw
    all_steps = [
        step
        for job in workflow["jobs"].values()
        for step in job.get("steps", [])
    ]
    steps_text = "\n".join(str(step.get("run", "")) + str(step.get("with", "")) for step in all_steps)
    assert "xcodegen generate" in steps_text
    assert "xcodebuild test" in steps_text
    assert "-unsigned.ipa" in steps_text
    assert "Assets.car" in steps_text
    assert "default.metallib" in steps_text
    assert "CFBundleIcons" in steps_text
    assert "SYMMROOT" not in workflow_raw
    push_cfg = workflow.get("on", workflow.get(True, {})).get("push", {})
    paths_ignore = push_cfg.get("paths-ignore", [])
    assert "STATE.md" in paths_ignore
    assert "docs/**" in paths_ignore
    assert "GlassMusicSources/**" in paths_ignore
    assert workflow.get("concurrency", {}).get("cancel-in-progress") is True

    gm_workflow = yaml.safe_load((ROOT / ".github" / "workflows" / "build-glassmusic.yml").read_text(encoding="utf-8"))
    assert list(gm_workflow["jobs"].keys()) == ["build-and-test-glassmusic"]


def test_version_changelog_and_app_icon():
    from PIL import Image

    semver_pattern = r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-(alpha|beta|rc)\.[1-9]\d*)?$"
    version = (ROOT / "VERSION").read_text(encoding="utf-8").strip()
    assert re.match(semver_pattern, version), f"Expected valid SemVer in VERSION, got {version}"
    short_version = version.split("-", 1)[0]
    project_cfg = yaml.safe_load((ROOT / "project.yml").read_text(encoding="utf-8"))
    assert project_cfg["targets"]["GlassMPV"]["settings"]["base"]["MARKETING_VERSION"] == short_version

    gm_version = (ROOT / "VERSION.glassmusic").read_text(encoding="utf-8").strip()
    assert re.match(semver_pattern, gm_version), f"Expected valid SemVer in VERSION.glassmusic, got {gm_version}"
    gm_short_version = gm_version.split("-", 1)[0]
    assert project_cfg["targets"]["GlassMusic"]["settings"]["base"]["MARKETING_VERSION"] == gm_short_version

    gm_workflow_raw = (ROOT / ".github" / "workflows" / "build-glassmusic.yml").read_text(encoding="utf-8")
    assert "VERSION.glassmusic" in gm_workflow_raw
    assert 'MARKETING_VERSION="0.5.0"' not in gm_workflow_raw

    changelog = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8")
    assert f"[v{version}]" in changelog

    release_info = (ROOT / "Sources" / "Models" / "AppReleaseInfo.swift").read_text(encoding="utf-8")
    assert f'releaseTag = "{version}"' in release_info, f"AppReleaseInfo.releaseTag must match VERSION ({version})"

    icon_path = ROOT / "Resources" / "Assets.xcassets" / "AppIcon.appiconset" / "AppIcon-1024.png"
    assert icon_path.is_file(), f"Missing AppIcon: {icon_path}"
    with Image.open(icon_path) as img:
        assert img.size == (1024, 1024)
        assert img.mode == "RGB"


def test_info_plist_valid_and_120hz_enabled():
    with (ROOT / "Sources" / "Info.plist").open("rb") as fh:
        plist = plistlib.load(fh)
    assert plist["CADisableMinimumFrameDurationOnPhone"] is True
    assert plist["UIFileSharingEnabled"] is True
    assert plist["LSSupportsOpeningDocumentsInPlace"] is True
    assert plist["CFBundleDisplayName"] == "GlassMPV"
    ats = plist.get("NSAppTransportSecurity")
    assert isinstance(ats, dict) and ats.get("NSAllowsArbitraryLoads") is True, "Missing NSAppTransportSecurity"
    photo_desc = plist.get("NSPhotoLibraryUsageDescription")
    assert isinstance(photo_desc, str) and photo_desc.strip(), "Missing NSPhotoLibraryUsageDescription"
    photo_add_desc = plist.get("NSPhotoLibraryAddUsageDescription")
    assert isinstance(photo_add_desc, str) and photo_add_desc.strip(), "Missing NSPhotoLibraryAddUsageDescription"
    query_schemes = plist.get("LSApplicationQueriesSchemes")
    assert isinstance(query_schemes, list) and "quark" in query_schemes, "Missing quark in LSApplicationQueriesSchemes"


def _strip_comments_and_strings(source: str) -> str:
    """Strip Swift line/block comments and string literals while respecting \\(...)."""
    out: list[str] = []
    i = 0
    n = len(source)
    in_line_comment = False
    block_depth = 0
    in_string = False
    interp_paren_depths: list[int] = []

    while i < n:
        ch = source[i]
        nxt = source[i + 1] if i + 1 < n else ""

        if in_line_comment:
            if ch == "\n":
                in_line_comment = False
                out.append(ch)
            i += 1
            continue

        if block_depth > 0:
            if ch == "/" and nxt == "*":
                block_depth += 1
                i += 2
            elif ch == "*" and nxt == "/":
                block_depth -= 1
                i += 2
            else:
                i += 1
            continue

        if in_string:
            if ch == "\\" and i + 1 < n:
                if nxt == "(":
                    in_string = False
                    interp_paren_depths.append(1)
                    out.append("(")
                    i += 2
                    continue
                i += 2
                continue
            if ch == '"':
                in_string = False
            i += 1
            continue

        if ch == "/" and nxt == "/":
            in_line_comment = True
            i += 2
        elif ch == "/" and nxt == "*":
            block_depth = 1
            i += 2
        elif ch == '"':
            in_string = True
            i += 1
        else:
            if interp_paren_depths:
                if ch == "(":
                    interp_paren_depths[-1] += 1
                elif ch == ")":
                    interp_paren_depths[-1] -= 1
                    if interp_paren_depths[-1] == 0:
                        interp_paren_depths.pop()
                        in_string = True
            out.append(ch)
            i += 1

    return "".join(out)


def _assert_swift_delimiters_balanced(path: Path) -> None:
    text = path.read_text(encoding="utf-8")
    assert text.strip(), f"Empty Swift file: {path}"
    cleaned = _strip_comments_and_strings(text)
    pairs = {")": "(", "}": "{", "]": "["}
    stack: list[str] = []
    for ch in cleaned:
        if ch in "({[":
            stack.append(ch)
        elif ch in ")}]":
            assert stack and stack[-1] == pairs[ch], f"Unbalanced delimiter {ch} in {path}"
            stack.pop()
    assert not stack, f"Unclosed delimiters {stack} in {path}"


def test_swift_sources_non_empty_and_balanced():
    swift_files = sorted((ROOT / "Sources").rglob("*.swift"))
    assert len(swift_files) >= 20

    test_generator = ROOT / "Sources" / "Engine" / "TestVideoGenerator.swift"
    assert test_generator.is_file(), f"Missing {test_generator}"
    swift_test_files = _resolve_swift_test_files()

    for path in swift_files + swift_test_files:
        _assert_swift_delimiters_balanced(path)

    for required_split_file in (
        ROOT / "Sources" / "Engine" / "MP4HEV1StreamPatcher.swift",
        ROOT / "Sources" / "Engine" / "ProxyUpstreamRelays.swift",
        ROOT / "Sources" / "Engine" / "SampleBufferDisplayContainerView.swift",
        ROOT / "Sources" / "Engine" / "OpticalFlowSchedulingAndPacing.swift",
        ROOT / "Sources" / "Engine" / "HEVCFormatNormalizer.swift",
        ROOT / "Sources" / "Engine" / "OpticalFlowPlanningAndBudget.swift",
        ROOT / "Sources" / "Engine" / "OpticalFlowPlayerController+RemoteStream.swift",
        ROOT / "Sources" / "Engine" / "OpticalFlowPlayerController+LocalDecode.swift",
        ROOT / "Sources" / "Engine" / "RealDeviceDiagnosticSuite.swift",
        ROOT / "Sources" / "UI" / "PlayerCoordinator.swift",
        ROOT / "Sources" / "UI" / "PlayerControlStrips.swift",
        ROOT / "Sources" / "UI" / "PlayerDiagnosticAndSettingsSheets.swift",
        ROOT / "Sources" / "UI" / "PlayerLibraryAndSubtitleSheets.swift",
        ROOT / "tests" / "GlassMPVTests.swift",
        ROOT / "tests" / "OpticalFlowAlgorithmTests.swift",
        ROOT / "tests" / "LocalHTTPStreamProxyTests.swift",
        ROOT / "tests" / "OpticalFlowSchedulingTests.swift",
        ROOT / "tests" / "CloudMediaAndPersistenceTests.swift",
    ):
        assert required_split_file.is_file(), f"Missing modularized file {required_split_file}"

    importer = ROOT / "Sources" / "Engine" / "LocalMediaImporter.swift"
    assert importer.is_file(), f"Missing {importer}"
    importer_src = importer.read_text(encoding="utf-8")
    assert "MovieFileTransferable" in importer_src
    assert "LocalMediaImporter" in importer_src
    assert "NSFileCoordinator" in importer_src
    assert "startAccessingSecurityScopedResource" in importer_src

    options_path = ROOT / "Sources" / "Models" / "OpticalFlowOptions.swift"
    assert options_path.is_file(), f"Missing {options_path}"
    options_src = options_path.read_text(encoding="utf-8")
    assert "enum InterpolationMode" in options_src
    assert "enum OpticalFlowTargetFPS" in options_src
    assert "enum InterpolationEnginePreference" in options_src
    assert "fps72" not in options_src
    assert "smartPresets" in options_src
    assert "activeCapsuleSummary" in options_src

    enhance_opts = ROOT / "Sources" / "Models" / "VideoEnhancementOptions.swift"
    assert enhance_opts.is_file(), f"Missing {enhance_opts}"
    enhance_opts_src = enhance_opts.read_text(encoding="utf-8")
    assert "enum VideoEnhancementPreset" in enhance_opts_src
    assert "enum VideoEnhancementPlanner" in enhance_opts_src

    metal_enhancer = ROOT / "Sources" / "Engine" / "MetalVideoEnhancer.swift"
    assert metal_enhancer.is_file(), f"Missing {metal_enhancer}"
    metal_enhancer_files = sorted((ROOT / "Sources" / "Engine").glob("MetalVideoEnhancer*.swift"))
    metal_enhancer_src = "\n".join(p.read_text(encoding="utf-8") for p in metal_enhancer_files)
    assert "private static let shaderSource" not in metal_enhancer_src
    assert "MetalShaderLibrary.loadDefaultLibrary" in metal_enhancer_src
    assert "final class MetalVideoEnhancer" in metal_enhancer_src
    assert "MTLFXSpatialScaler" in metal_enhancer_src
    assert "renderToLayer" in metal_enhancer_src
    assert "renderToLayerStatus" in metal_enhancer_src
    assert "displayEnhanceYUVFragment" in metal_enhancer_src
    assert "allowPassthrough" in metal_enhancer_src
    assert "shouldAutoMetalFXUpscaleOpticalFlow" in metal_enhancer_src
    assert "opticalFlowDownsampleRestoreParameters" in metal_enhancer_src
    assert "displayFlowWarpYUVFragment" in metal_enhancer_src
    assert "splatFlowToMidpoint" in metal_enhancer_src
    assert "resolveMidpointFlowAndVisibility" in metal_enhancer_src
    assert "renderFlowWarpedToLayerStatus" in metal_enhancer_src
    assert "recommendedAutoMetalFXDimensions" in metal_enhancer_src
    assert "yuvToLinearEDRClean" in metal_enhancer_src
    assert "bicubicUpscaleHDR" in metal_enhancer_src
    assert "flowScaleX" in metal_enhancer_src
    assert "biPlanarMetalFormats" in metal_enhancer_src
    assert "isPQTransferBuffer" in metal_enhancer_src

    shader_loader = ROOT / "Sources" / "Metal" / "MetalShaderLibrary.swift"
    assert shader_loader.is_file(), f"Missing {shader_loader}"
    video_metal = ROOT / "Sources" / "Metal" / "VideoEnhancer.metal"
    assert video_metal.is_file(), f"Missing {video_metal}"
    video_metal_src = video_metal.read_text(encoding="utf-8")
    for fn_sym in (
        "displayEnhanceYUVFragment",
        "displayEnhanceBGRAWithDetailFragment",
        "linearToPerceptualLumaF",
        "restoreHDRLinearPerceptualF",
        "computeStatic4KHighFreqDeltaF",
        "sampleLumaNeutralCubicH",
        "displayFlowWarpYUVFragment",
        "splatFlowToMidpoint",
        "resolveMidpointFlowAndVisibility",
        "nearestSampler",
        "toneMapPQToSDR709H",
        "edrSoftKneeF",
        "bt2020ToBT709LinearF",
        "maxNeighborFlowJump",
    ):
        assert fn_sym in video_metal_src, f"Missing {fn_sym} in VideoEnhancer.metal"

    diag_suite = (ROOT / "Sources" / "Engine" / "RealDeviceDiagnosticSuite.swift").read_text(encoding="utf-8")
    assert "hdr-rcas-60fps-fullres" in diag_suite
    assert "benchmarkLowLatency60fps" in diag_suite
    assert "benchmarkANE60WithVTSR" in diag_suite
    remote_worker = (ROOT / "Sources" / "Engine" / "RemoteStreamOpticalFlowWorker.swift").read_text(encoding="utf-8")
    assert "detailAssistedPixelBuffer" in remote_worker
    assert "shouldAttachRawDetailReference" in remote_worker
    assert "shouldEnableANEVTSuperResolution" in remote_worker
    container_src = (ROOT / "Sources" / "Engine" / "SampleBufferDisplayContainerView.swift").read_text(encoding="utf-8")
    assert "resolveTargetEDRHeadroom" in container_src

    pyramid_metal = ROOT / "Sources" / "Metal" / "PyramidOpticalFlow.metal"
    assert pyramid_metal.is_file(), f"Missing {pyramid_metal}"
    pyramid_metal_src = pyramid_metal.read_text(encoding="utf-8")
    for fn_sym in (
        "computeSceneCutStats",
        "bilateralSmoothFlow",
        "buildFeatureFromLuma",
        "medianFilterFlow3x3",
        "sanitizeLocalFlowReliability",
        "flashPosAcc",
        "fbBadAcc",
    ):
        assert fn_sym in pyramid_metal_src, f"Missing {fn_sym} in PyramidOpticalFlow.metal"

    backend_proto = ROOT / "Sources" / "Engine" / "PlaybackBackendProtocol.swift"
    assert backend_proto.is_file(), f"Missing {backend_proto}"
    backend_proto_src = backend_proto.read_text(encoding="utf-8")
    assert "protocol PlaybackBackendControlling" in backend_proto_src
    assert "enum PlaybackBackendRouter" in backend_proto_src
    assert "struct PlaybackBackendCapabilities" in backend_proto_src

    proxy_all_src = "\n".join(
        (ROOT / "Sources" / "Engine" / name).read_text(encoding="utf-8")
        for name in ("LocalHTTPStreamProxy.swift", "MP4HEV1StreamPatcher.swift", "ProxyUpstreamRelays.swift")
    )
    for sym in (
        "NWListener",
        "mergeSetCookieHeaders",
        "rewriteHLSManifest",
        "patchHEV1ToHVC1",
        "MP4HEV1StreamPatcher",
        "ProxyUpstreamSessionPool",
        "httpErrorStatus",
        "startsAtFileOffsetZero",
        "highWaterBytes",
        "ProxyRouteChunkCache",
        "ParallelChunkedStreamRelay",
        "streamChunk",
        "pruneOutOfWindowTasks",
        "initialSubscribers",
        "parseContentRangeTotalLength",
        "cancelActiveChunkCaches",
        "hlsManifestRewriter",
        "buildHLSSegmentRetryURL",
        "proxyDiagnosticSummary",
        "StreamContainerMagicProbe",
        "isLoopbackPortAccepting",
        "restartListener",
    ):
        assert sym in proxy_all_src, f"Missing {sym} in LocalHTTPStreamProxy modules"

    for required_cloud_file in (
        ROOT / "Sources" / "Models" / "MediaSourceModels.swift",
        ROOT / "Sources" / "Models" / "SubtitleModels.swift",
        ROOT / "Sources" / "Models" / "WatchHistoryStore.swift",
        ROOT / "Sources" / "Models" / "UserPreferencesStore.swift",
        ROOT / "Sources" / "Engine" / "MediaSourceClients.swift",
        ROOT / "Sources" / "Engine" / "MetalPyramidOpticalFlow.swift",
        ROOT / "Sources" / "Engine" / "RemoteStreamOpticalFlowWorker.swift",
        ROOT / "Sources" / "Engine" / "SubtitleManager.swift",
        ROOT / "Sources" / "UI" / "CloudMediaLibraryView.swift",
        ROOT / "Sources" / "UI" / "PlayerGestureOverlay.swift",
        ROOT / "Sources" / "UI" / "InfuseHomeShellView.swift",
        ROOT / "Sources" / "UI" / "PlayerUnifiedSettingsSheet.swift",
    ):
        assert required_cloud_file.is_file(), f"Missing {required_cloud_file}"

    gesture_src = (ROOT / "Sources" / "UI" / "PlayerGestureOverlay.swift").read_text(encoding="utf-8")
    assert "enum PlayerGestureMath" in gesture_src
    assert "pinchTargetAspectFill" in gesture_src
    assert "struct PlayerGestureOverlay" in gesture_src
    assert "MPVolumeView" in gesture_src

    cloud_view_src = (ROOT / "Sources" / "UI" / "CloudMediaLibraryView.swift").read_text(encoding="utf-8")
    assert "struct CloudDirectoryBrowserView" in cloud_view_src

    remote_worker_src = (ROOT / "Sources" / "Engine" / "RemoteStreamOpticalFlowWorker.swift").read_text(encoding="utf-8")
    for sym in (
        "RemoteOpticalFlowBudgetPlanner",
        "OpticalFlowBudgetGuard",
        "preparedBuffer",
        "shouldEmitPreparedOriginalFrame",
        "warmupPairsRemaining",
        "isCatchUpOverload",
        "shouldUseHybridFlowWarp",
        "flowResolutionCaps",
        "recommendedMetalFlowPacerLagSeconds",
        "consecutiveLowLatencyErrors",
        "lowLatencyFailedForSession",
        "FlowVectorCalibrator",
        "selectOptimalFlowSourceFormat",
        "decodeFloat16",
        "shouldForceNormalizeSourceBuffer",
        "recommendedFlowQueueCap",
        "recommendedRemoteANEQueueCap",
        "isDecodeLookaheadEnabled",
        "effectivePacerLagSeconds",
        "MetalPyramidOpticalFlowEngine",
        "OpticalFlowAnomalyEvent",
    ):
        assert sym in remote_worker_src, f"Missing {sym} in RemoteStreamOpticalFlowWorker.swift"
    assert "256×144→" not in remote_worker_src

    metal_flow_src = (ROOT / "Sources" / "Engine" / "MetalPyramidOpticalFlow.swift").read_text(encoding="utf-8")
    assert "private static let shaderSource" not in metal_flow_src
    assert "MetalShaderLibrary.loadDefaultLibrary" in metal_flow_src
    assert "final class MetalPyramidOpticalFlowEngine" in metal_flow_src
    for sym in (
        "computeSceneCutStats",
        "bilateralSmoothFlow",
        "buildFeatureFromLuma",
        "medianFilterFlow3x3",
        "sanitizeLocalFlowReliability",
        "nonFiniteFlowCount",
        "evaluateSceneCut",
        "OpticalFlowFallbackReason",
        "evaluateFallbackReason",
        "signedFlashRatio",
        "fbInconsistentRatio",
    ):
        assert sym in metal_flow_src, f"Missing {sym} in MetalPyramidOpticalFlow.swift"

    diag_suite_src = (ROOT / "Sources" / "Engine" / "RealDeviceDiagnosticSuite.swift").read_text(encoding="utf-8")
    assert "enum RealDeviceDiagnosticSuite" in diag_suite_src
    assert "func runAllChecks()" in diag_suite_src
    assert "enum FlowDiagnosticSnapshotBuilder" in diag_suite_src
    assert "struct CapturedInterpolationFrameContext" in diag_suite_src

    sub_models_src = (ROOT / "Sources" / "Models" / "SubtitleModels.swift").read_text(encoding="utf-8")
    assert "SubtitleParser" in sub_models_src
    assert "SubtitleCue" in sub_models_src
    assert "SubtitleAppearancePreset" in sub_models_src
    assert "SubtitleTextLayout" in sub_models_src
    assert "SubtitleTrackMatcher" in sub_models_src

    sub_mgr_src = (ROOT / "Sources" / "Engine" / "SubtitleManager.swift").read_text(encoding="utf-8")
    assert "final class SubtitleManager" in sub_mgr_src
    assert "AVPlayerItemLegibleOutput" in sub_mgr_src
    assert "buildCloudSubtitleCandidates" in sub_mgr_src

    history_src = (ROOT / "Sources" / "Models" / "WatchHistoryStore.swift").read_text(encoding="utf-8")
    assert "final class WatchHistoryStore" in history_src
    assert "WatchHistoryEntry" in history_src
    assert "cloudParentFolderKey" in history_src
    assert "cachedSubtitleCandidates" in history_src

    media_clients_src = (ROOT / "Sources" / "Engine" / "MediaSourceClients.swift").read_text(encoding="utf-8")
    assert "getTokenForQrcodeLogin" in media_clients_src
    assert "getServiceTicketByQrcodeToken" in media_clients_src

    engine_all_src = _combined_swift_text(ROOT / "Sources" / "Engine")
    vt_engine = (ROOT / "Sources" / "Engine" / "VTOpticalFlowEngine.swift").read_text(encoding="utf-8")
    assert "MPVUI" not in engine_all_src
    assert "MPV 超分核" not in engine_all_src
    assert "MPVPlayerController" not in engine_all_src
    assert "override class var layerClass" not in engine_all_src
    assert "videoDecoderSpecification:" not in engine_all_src
    for sym in (
        "kCMSampleAttachmentKey_DisplayImmediately",
        "interpolatedFrameCount",
        "failedInterpolationCount",
        "diagnosticLogs",
        "SuperResolutionPolicy",
        "#if targetEnvironment(simulator)",
        "OpticalFlowSyntheticClock",
        "requiresFlushToResumeDecoding",
        "preferredTransform",
        "pendingFirstFrame",
        "averageInterpolationMs",
        "layer.addSublayer(displayLayer)",
        "nonisolated static func isQuarterTurnTransform",
        "nonisolated static func normalizedRotationTransform",
        "func markReaderEOF()",
        "formatDetailedError",
        "buildReaderSettingsTiers",
        "openAssetReaderWithFallback",
        "AVMutableComposition",
        "normalizeSourceBufferIfNeeded",
        "OpticalFlowPTSReorderBuffer",
        "HEVCFormatNormalizer",
        "VTDecompressionSessionHolder",
        "openCompressedPassthroughReader",
        "createDecompressionSessionWithFallback",
        "decoderSpecification:",
        "OpticalFlowBackendKind",
        "OpticalFlowCandidate",
        "struct OpticalFlowCandidate: Hashable",
        "OpticalFlowResolutionPlanner",
        "ActiveOpticalFlowConfiguration",
        "VTFrameRateConversionConfiguration",
        "VTFrameRateConversionParameters",
        "activeBackendLabel",
        "activateCandidate",
        "queryDimensionBounds",
        "interpolationExhausted",
        "OpticalFlowPhaseScheduler",
        "OpticalFlowBudgetGuard",
        "recommendedQueueLimits",
        "targetSummaryBadge",
        "downgradeResolutionIfPossible",
        "downgradeTargetFPSIfPossible",
        "updateQueueLimits",
        "readMaxQueuedFrames",
        "readPrebufferFrameTarget",
        "lowLatencyExponent",
        "selectOptimalPixelFormat",
        "nativeDecodePixelFormats",
        "awaitingClockCatchUpAfterSwitch",
        "thermalMaxTargetTier",
        "isPassthroughForced",
        "isInterpolationEnabled",
        "runPassthroughTask",
        "let preferFRC = false",
        "HH:mm:ss.SSS",
        "preferredDynamicRange",
        "isDolbyVision",
        "updateTargetConfiguration",
        "applyUserSwitchInPlace",
        "UIUpdateLink",
        "pulseProMotionCommit",
        "OpticalFlowFramePacer",
        "OpticalFlowDecodedFramePipe",
        "recommendedDecodeDimensions",
        "effectivePowerThermalCap",
        "recommendedMetalMaxLongSide",
        ".latencyCritical",
        "PlaybackBackendControlling",
        "configureMetalEDR",
        "onRemoteStreamFailed",
        "canUseMetalDirectPath",
        "preservingCallbacks",
        "postSeekKeyframeGraceUntilPTS",
        "bufferStallCount",
        "flashBypassCount",
        "flowCollapseCount",
        "recommendedFlowWarpMetalMaxLongSide",
        "setRemoteInterpolationEnabled",
        "preferredForwardBufferDuration",
        "presentFlowWarpedFrame",
        "presentMetalFlowWarpedFrame",
        "RemoteDisplayCadenceGuard",
        "RemoteClockContinuityGuard",
        "shouldDecayStaleOutputFPS",
    ):
        assert sym in engine_all_src, f"Missing {sym} in Engine modules"

    task_start = vt_engine.index("private func runOpticalFlowTask(")
    task_end = vt_engine.index("#endif", task_start)
    optical_flow_task_body = vt_engine[task_start:task_end]
    assert ".lock()" not in optical_flow_task_body
    assert ".unlock()" not in optical_flow_task_body

    ui_all_src = _combined_swift_text(ROOT / "Sources" / "UI")
    assert "MPVUI" not in ui_all_src
    assert "MPVPlayerController" not in ui_all_src
    assert "MPVVideoSurface" not in ui_all_src
    assert "MPV 超分核" not in ui_all_src
    assert "playBuiltInSampleVideo" not in ui_all_src
    assert "内置 3 秒" not in ui_all_src
    assert ".fileImporter(" not in ui_all_src
    for sym in (
        "import PhotosUI",
        "PhotosPicker",
        "presentLocalVideoPicker()",
        "runRealDeviceSelfCheck()",
        "runHardwareSelfTestSuite()",
        "compactStatsHUD",
        "showStatsHUD",
        "closeToHome()",
        "OrientationController",
        "DiagnosticLogExporter",
        "NativeShareSheetPresenter",
        "runtimeTimeline",
        "currentInterpolationVerdict",
        "startRuntimeTelemetrySampling()",
        "captureRuntimeTelemetrySample()",
        "activeBackendLabel",
        "opticalFlowTargetFPS",
        "setOpticalFlowTargetFPS",
        "selectFrameRateOption",
        "setEDREnabled",
        "setAspectFill",
        "setLooping",
        "retryWithoutInterpolation",
        "lastSessionSummary",
        "uiAuditLogs",
        "recordUISwitch",
        "DeviceDiagnosticsSampler",
        "SubtitleControlSheet",
        "CinematicSubtitleBlock",
        "WatchHistorySheet",
        "EpisodePlaylistSheet",
        "PlayerGestureOverlay",
        "subtitleManager",
        "watchHistoryStore",
        "reResolveCurrentCloudStream",
        "hydrateCloudFolderContextAfterResume",
        "PlayerOverlayLayoutPolicy",
        "orderedStreamVariantsForPicker",
        "CinemaScrubBar",
        "PlayerSystemStatusPill",
        "BufferingSpeedPill",
    ):
        assert sym in ui_all_src, f"Missing {sym} in UI modules"

    swift_tests_all_src = _combined_swift_text(ROOT / "tests")
    for test_sym in (
        "testOpticalFlowResolutionPlannerAndCandidateFallback",
        "testOpticalFlowPhaseSchedulerAndMultiTierTargets",
        "testOpticalFlowExponentPixelFormatAndThermalPolicy",
        "testCoordinatorIdempotencyAndPassthroughMode",
        "testDiagnosticLogUpgradeSessionSummaryAndMemorySampler",
        "testIdentifiableSelectionTagsDolbyVisionAndDisplaySwitches",
        "testVideoEnhancementPlannerAndMetalEnhancer",
        "testQuarkDriveClientParsersAndStreamSelection",
        "testEmbyClientParsersAndStreamBuilders",
        "testWebDAVPropfindXMLParser",
        "testMediaSourceStoreAndCloudPlaybackRequest",
        "testLocalHTTPStreamProxyParsersCookieMergeAndHLSRewrite",
        "testLocalHTTPStreamProxyLiveLoopbackRoundTrip",
        "testMetalDirectRendererAspectMathAndZeroWaitMetrics",
        "testQuarkQRLoginParsingAndURLBuilder",
        "testMetalDrawableSizingAndTelemetryThrottling",
        "testLocalHTTPStreamProxyHEV1ToHVC1RewriteAndChunkBoundary",
        "testRemoteOpticalFlowBudgetPlannerAndAdaptiveLag",
        "testSubtitleParserSRTWebVTTASSAndActiveLookup",
        "testWatchHistoryStorePersistenceProgressAndContinueWatching",
        "testMetalDirectPassthroughModeForHighFPSOriginalQuality",
        "testPlayerGestureMathZonesScrubAndLevels",
        "testLocalHTTPStreamProxyErrorStatusAndMediaHeaders",
        "testUserPreferencesStorePinnedFoldersAndSkipIntro",
        "testPlayerGestureMathPinchZoom",
        "testMP4HEV1StreamPatcherBoxAwareMdatSkipAndTailMoov",
        "testAutoMetalFXUpscaleOpticalFlowDecision",
        "testLocalHTTPStreamProxyParallelChunkedRangeAndCacheReuse",
        "testHybrid4KFlowWarpPlannerAndMetalRender",
        "testLocalHTTPStreamProxyHLSAndMislabeledFMP4VariantSwitch",
        "testEndToEndSimulatorRemoteVariantSwitchPlayback",
        "testPlayerOverlayNonOverlapAndTimelineRetention",
        "testMetalPyramidOpticalFlowRealMotionAccuracyAndSharpness",
        "testRemoteDisplayCadenceGuardAndHighFPSQueueCapNoDrops",
        "testRemoteSourceNormalizationAndVariantSwitchMetalFlow",
        "testNonInterpolatedDisplayRatePreventsLTPOFrameDrop",
        "testMetalPyramidAntiGhostingAndSharpMovingEdge",
        "testRemoteBackwardSeekResetsClockAndPreserves120FPS",
        "testMetalPyramidFastPanNoFalseSceneCutAndWarpSharpness",
        "testOptimizedVideoInfoHUDFormattingAndStallDecay",
        "testMetalPyramidMidpointSplattingZeroGhostAcross120FPSPhases",
        "testMemoryGuardsDrawableCapAndHLSSegment400RetryURL",
        "testHDR10EightBitMetalPathAndLoadPreservesFallbackCallbacks",
        "testProgressiveChunkStreamingTTFBAndPostSeekKeyframeGrace",
        "testHDR10PQZeroBlackNoNaNAndFlowAnomalyTelemetry",
        "testPrecompiledMetallibAndTrueEDRHDR10TenBitPipeline",
        "testMetalPyramidFlashStrobeBypassAndNoGarble",
        "testMetalPyramidMovingPersonPQDarkNoiseCleanWarp",
        "testMetalPyramidSplatRejectsBrokenHighSpeedVectors",
        "testRealDeviceDiagnosticSuiteAllSixChecksPass",
        "testDiagnosticSelfCheckPreservesLastSessionAndFullAnomalyTelemetry",
        "testPlaybackBackendRouterAndCapabilities",
        "testMetalPyramidLocalFlashZeroWarpNoTearing",
        "testFlowDiagnosticQuadSnapshotRendersValidPNG",
        "testInterpolationEnginePreferencePersistenceAndCoordinatorSwitch",
        "testFP16HDRMetalFXAndLinearCASPreservesEDRHeadroom",
        "testStreamContainerMagicProbeDetectsMKVHTMLAndMP4",
        "testLocalHTTPStreamProxyLoopbackProbeAndRestartRecovery",
        "testCinematicSubtitleStyleMigrationAndBilingualLayout",
        "testSubtitleSmartMatchingChinesePriorityAndSingleMovieFolder",
        "testWatchHistoryCloudFolderAndSubtitlePersistenceAndQuarkParentParsing",
        "testProxyRollingDownloadSpeedAndFormatter",
        "testPlayerBufferingSpeedBannerAndCinemaUIHelpers",
        "testRemoteANEQueueCapAndHotDisableBounds",
        "testUnplayableVariantOrderingAndBadgeFormatting",
        "testHighFPSQueueCapLookaheadAndVTSRFirstDowngrade",
        "testSystemHDR10EDRMetadataAndPrimariesSeparation",
        "testLookaheadMonotonicPullBackpressureAndCrossSeekStaleDrop",
    ):
        assert test_sym in swift_tests_all_src, f"Missing {test_sym} in tests/*.swift"

    orientation_ctrl = ROOT / "Sources" / "UI" / "OrientationController.swift"
    assert orientation_ctrl.is_file(), f"Missing {orientation_ctrl}"
    orientation_src = orientation_ctrl.read_text(encoding="utf-8")
    assert "enterVideoLandscape" in orientation_src
    assert "returnToHomeOrientation" in orientation_src

    log_exporter = ROOT / "Sources" / "UI" / "DiagnosticLogExporter.swift"
    assert log_exporter.is_file(), f"Missing {log_exporter}"
    log_exporter_src = log_exporter.read_text(encoding="utf-8")
    assert "DiagnosticLogExporter" in log_exporter_src
    assert "NativeShareSheetPresenter" in log_exporter_src
    assert "runtimeTimeline" in log_exporter_src
    assert "Runtime Telemetry Timeline" in log_exporter_src
    assert "Hardware Self-Test Suite" in log_exporter_src
    assert "MPV Logs" not in log_exporter_src

    doc_picker = ROOT / "Sources" / "UI" / "NativeDocumentPickerPresenter.swift"
    assert doc_picker.is_file(), f"Missing {doc_picker}"
    doc_picker_src = doc_picker.read_text(encoding="utf-8")
    assert "UIDocumentPickerViewController" in doc_picker_src
    assert "asCopy: true" in doc_picker_src

    diag_suite = ROOT / "Sources" / "Engine" / "RealDeviceDiagnosticSuite.swift"
    assert diag_suite.is_file(), f"Missing {diag_suite}"
    diag_suite_src = diag_suite.read_text(encoding="utf-8")
    assert "VTLowLatencySuperResolutionScalerConfiguration" in diag_suite_src
    assert "runANENeuralSuperResolutionBenchmark" in diag_suite_src

    telemetry_path = ROOT / "Sources" / "Models" / "PlaybackTelemetry.swift"
    assert telemetry_path.is_file(), f"Missing {telemetry_path}"
    telemetry_src = telemetry_path.read_text(encoding="utf-8")
    assert "PlaybackHUDMetrics" in telemetry_src
    assert "ThermalLevel" in telemetry_src
    assert "MPVProbeSnapshot" not in telemetry_src
    assert "InterpolationVerdict" in telemetry_src
    assert "RuntimeTelemetrySample" in telemetry_src
    assert "DeviceDiagnosticsSampler" in telemetry_src
    assert "task_self_trap()" in telemetry_src
    assert "mach_task_self_" not in telemetry_src
    assert "SessionDiagnosticSummary" in telemetry_src
    assert "resolveResolutionModeBadge" in telemetry_src
    assert "performanceSummary" in telemetry_src


def test_lessons_learned_and_research_documented():
    lessons_path = ROOT / "docs" / "LESSONS_LEARNED.md"
    assert lessons_path.is_file(), f"Missing {lessons_path}"
    content = lessons_path.read_text(encoding="utf-8")
    headings = re.findall(r"^## \d+\.", content, flags=re.MULTILINE)
    assert len(headings) == 9, f"Expected 9 numbered sections in LESSONS_LEARNED.md, found {headings}"

    research_path = ROOT / "docs" / "INTERPOLATION_ARCHITECTURE_RESEARCH.md"
    assert research_path.is_file(), f"Missing {research_path}"
    research_src = research_path.read_text(encoding="utf-8")
    assert "MEMC_RIFE_STD.vpy" in research_src
    assert "MEMC_SVP_LQ.vpy" in research_src
    assert "VTFrameProcessor" in research_src


def test_swift_preflight_static_gates():
    preflight_path = ROOT / "scripts" / "swift_preflight.py"
    assert preflight_path.is_file(), f"Missing {preflight_path}"
    spec = importlib.util.spec_from_file_location("swift_preflight", preflight_path)
    assert spec is not None and spec.loader is not None
    mod = importlib.util.module_from_spec(spec)
    sys.modules["swift_preflight"] = mod
    spec.loader.exec_module(mod)
    violations = mod.run_preflight(ROOT)
    assert violations == [], f"Swift preflight gate failed:\n" + "\n".join(violations)
