#!/usr/bin/env python3
"""Writes CardioSense.xcodeproj (folder-synchronized groups, so new source files need no edits here)."""
from pathlib import Path

root = Path(__file__).resolve().parent.parent
ids = {}


def i(name):
    ids.setdefault(name, f"CA{len(ids) + 1:022X}")
    return ids[name]


def val(v):
    if isinstance(v, dict):
        return "{" + "".join(f"{val(k)} = {val(x)}; " for k, x in v.items()) + "}"
    if isinstance(v, list):
        return "(" + "".join(f"{val(x)}, " for x in v) + ")"
    s = str(v)
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


objects = {}


def obj(key_, isa, /, **kw):
    objects[i(key_)] = {"isa": isa, **kw}
    return i(key_)


APP, WATCH, WIDGET, UI = "CardioSense", "CardioSenseWatch", "CardioWidgets", "CardioSenseUITests"
folders = {APP: "App/iOS", WATCH: "App/Watch", WIDGET: "App/Widgets", UI: "App/UITests"}
products = {APP: ("CardioSense.app", "wrapper.application"), WATCH: ("CardioSenseWatch.app", "wrapper.application"),
            WIDGET: ("CardioWidgets.appex", "wrapper.app-extension"), UI: ("CardioSenseUITests.xctest", "wrapper.cfbundle")}
types = {APP: "com.apple.product-type.application", WATCH: "com.apple.product-type.application",
         WIDGET: "com.apple.product-type.app-extension", UI: "com.apple.product-type.bundle.ui-testing"}

common = {"SWIFT_VERSION": "5.0", "CODE_SIGN_STYLE": "Automatic", "CODE_SIGN_IDENTITY": "-", "CURRENT_PROJECT_VERSION": "1",
          "MARKETING_VERSION": "1.0", "GENERATE_INFOPLIST_FILE": "YES", "PRODUCT_NAME": "$(TARGET_NAME)"}
ios = {"SDKROOT": "iphoneos", "IPHONEOS_DEPLOYMENT_TARGET": "18.0", "TARGETED_DEVICE_FAMILY": "1"}
watch = {"SDKROOT": "watchos", "WATCHOS_DEPLOYMENT_TARGET": "11.0", "TARGETED_DEVICE_FAMILY": "4", "SKIP_INSTALL": "YES"}
health = "Reads heart and activity measurements for on-device research analysis. Nothing is uploaded."
motion = "Records movement during sessions you start, to judge signal quality."
settings = {
    APP: {**common, **ios, "PRODUCT_BUNDLE_IDENTIFIER": "com.cardiosense.research",
          "CODE_SIGN_ENTITLEMENTS": "App/Config/App.entitlements",
          "INFOPLIST_KEY_CFBundleDisplayName": "CardioSense",
          "INFOPLIST_KEY_NSHealthShareUsageDescription": health,
          "INFOPLIST_KEY_NSMotionUsageDescription": motion,
          "INFOPLIST_KEY_NSBluetoothAlwaysUsageDescription": "Connects to a research heart-rate or PPG sensor you choose.",
          "INFOPLIST_KEY_UILaunchScreen_Generation": "YES",
          "INFOPLIST_KEY_UISupportedInterfaceOrientations": "UIInterfaceOrientationPortrait"},
    WATCH: {**common, **watch, "PRODUCT_BUNDLE_IDENTIFIER": "com.cardiosense.research.watchkitapp",
            "CODE_SIGN_ENTITLEMENTS": "App/Config/App.entitlements",
            "INFOPLIST_KEY_CFBundleDisplayName": "CardioSense",
            "INFOPLIST_KEY_NSHealthShareUsageDescription": health,
            "INFOPLIST_KEY_NSMotionUsageDescription": motion,
            "INFOPLIST_KEY_WKApplication": "YES",
            "INFOPLIST_KEY_WKCompanionAppBundleIdentifier": "com.cardiosense.research"},
    WIDGET: {**common, **watch, "PRODUCT_BUNDLE_IDENTIFIER": "com.cardiosense.research.watchkitapp.widgets",
             "CODE_SIGN_ENTITLEMENTS": "App/Config/Widget.entitlements", "INFOPLIST_FILE": "App/Config/Widget-Info.plist",
             "INFOPLIST_KEY_CFBundleDisplayName": "CardioSense"},
    UI: {**common, **ios, "PRODUCT_BUNDLE_IDENTIFIER": "com.cardiosense.research.uitests", "TEST_TARGET_NAME": APP},
}


def configs(owner, values):
    out = []
    for c in ("Debug", "Release"):
        extra = {}
        if owner == "project":
            extra = ({"SWIFT_OPTIMIZATION_LEVEL": "-Onone", "ONLY_ACTIVE_ARCH": "YES", "ENABLE_TESTABILITY": "YES",
                      "SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG", "DEBUG_INFORMATION_FORMAT": "dwarf"} if c == "Debug"
                     else {"SWIFT_COMPILATION_MODE": "wholemodule"})
        out.append(obj(f"{owner}-{c}", "XCBuildConfiguration", name=c, buildSettings={**values, **extra}))
    return obj(f"{owner}-configs", "XCConfigurationList", buildConfigurations=out, defaultConfigurationName="Release",
               defaultConfigurationIsVisible="0")


package = obj("package", "XCLocalSwiftPackageReference", relativePath="CardioKit")
for t in folders:
    obj(f"group-{t}", "PBXFileSystemSynchronizedRootGroup", path=folders[t], sourceTree="<group>")
    name, kind = products[t]
    obj(f"product-{t}", "PBXFileReference", explicitFileType=kind, path=name, sourceTree="BUILT_PRODUCTS_DIR", includeInIndex="0")


def dependency(owner, target):
    proxy = obj(f"proxy-{owner}-{target}", "PBXContainerItemProxy", containerPortal=i("project"), proxyType="1",
                remoteGlobalIDString=i(f"target-{target}"), remoteInfo=target)
    return obj(f"dep-{owner}-{target}", "PBXTargetDependency", target=i(f"target-{target}"), targetProxy=proxy)


def embed(owner, child, name, spec, path):
    f = obj(f"embedfile-{owner}", "PBXBuildFile", fileRef=i(f"product-{child}"), settings={"ATTRIBUTES": ["RemoveHeadersOnCopy"]})
    return obj(f"embed-{owner}", "PBXCopyFilesBuildPhase", name=name, dstSubfolderSpec=spec, dstPath=path, files=[f],
               buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0")


for t in folders:
    phases = [obj(f"sources-{t}", "PBXSourcesBuildPhase", files=[], buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0")]
    deps, packages, frameworks = [], [], []
    if t != UI:
        product = obj(f"kit-{t}", "XCSwiftPackageProductDependency", productName="CardioKit", package=package)
        packages = [product]
        frameworks = [obj(f"kitfile-{t}", "PBXBuildFile", productRef=product)]
    phases.append(obj(f"frameworks-{t}", "PBXFrameworksBuildPhase", files=frameworks, buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0"))
    phases.append(obj(f"resources-{t}", "PBXResourcesBuildPhase", files=[], buildActionMask="2147483647", runOnlyForDeploymentPostprocessing="0"))
    if t == APP:
        phases.append(embed(t, WATCH, "Embed Watch Content", "16", "$(CONTENTS_FOLDER_PATH)/Watch"))
        deps = [dependency(t, WATCH)]
    if t == WATCH:
        phases.append(embed(t, WIDGET, "Embed Foundation Extensions", "13", ""))
        deps = [dependency(t, WIDGET)]
    if t == UI:
        deps = [dependency(t, APP)]
    obj(f"target-{t}", "PBXNativeTarget", name=t, productName=t, productType=types[t], productReference=i(f"product-{t}"),
        buildConfigurationList=configs(t, settings[t]), buildPhases=phases, buildRules=[], dependencies=deps,
        fileSystemSynchronizedGroups=[i(f"group-{t}")], packageProductDependencies=packages)

obj("products", "PBXGroup", children=[i(f"product-{t}") for t in folders], name="Products", sourceTree="<group>")
obj("main", "PBXGroup", children=[i(f"group-{t}") for t in folders] + [i("products")], sourceTree="<group>")
obj("project", "PBXProject", mainGroup=i("main"), productRefGroup=i("products"), compatibilityVersion="Xcode 16.0",
    buildConfigurationList=configs("project", {"CLANG_ENABLE_MODULES": "YES", "ENABLE_USER_SCRIPT_SANDBOXING": "YES"}),
    targets=[i(f"target-{t}") for t in folders], packageReferences=[package], projectDirPath="", projectRoot="",
    hasScannedForEncodings="0", knownRegions=["en", "Base"], developmentRegion="en")

body = "".join(f"\t\t{k} = {val(v)};\n" for k, v in objects.items())
(root / "CardioSense.xcodeproj/project.pbxproj").write_text(
    "// !$*UTF8*$!\n{\n\tarchiveVersion = 1;\n\tclasses = {};\n\tobjectVersion = 77;\n\tobjects = {\n"
    f"{body}\t}};\n\trootObject = {i('project')};\n}}\n")


def ref(t):
    return (f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{i("target-" + t)}" '
            f'BuildableName="{products[t][0]}" BlueprintName="{t}" ReferencedContainer="container:CardioSense.xcodeproj"/>')


for t, tests in ((APP, True), (WATCH, False)):
    testables = f'<Testables><TestableReference skipped="NO">{ref(UI)}</TestableReference></Testables>' if tests else ""
    (root / f"CardioSense.xcodeproj/xcshareddata/xcschemes/{t}.xcscheme").write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.7">
  <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
    <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref(t)}</BuildActionEntry>
  </BuildActionEntries></BuildAction>
  <TestAction buildConfiguration="Debug">{testables}</TestAction>
  <LaunchAction buildConfiguration="Debug"><BuildableProductRunnable>{ref(t)}</BuildableProductRunnable></LaunchAction>
  <ArchiveAction buildConfiguration="Release"/>
</Scheme>
''')
