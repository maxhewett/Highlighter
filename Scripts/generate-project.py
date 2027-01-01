#!/usr/bin/env python3
"""Deterministic native Xcode project. No root Swift package or external generator required."""
import hashlib, pathlib, json, shutil
root=pathlib.Path(__file__).resolve().parents[1]
def uid(s): return hashlib.sha1(s.encode()).hexdigest()[:24].upper()
objects={}
def add(key, **values): objects[uid(key)]=values; return uid(key)
libs={
 'SharedModels':[], 'DesignTokens':[], 'APIClient':['SharedModels'], 'GamePluginKit':['SharedModels'],
 'StorageEngine':['SharedModels'], 'VideoEngine':['SharedModels','DesignTokens'], 'VisionEngine':['SharedModels','GamePluginKit'],
 'EventEngine':['SharedModels'], 'ClipEngine':['SharedModels','EventEngine'],
 'MediaEngine':['SharedModels','StorageEngine','VideoEngine','VisionEngine','GamePluginKit','ClipEngine','EventEngine'], 'MediaIngestion':['SharedModels','StorageEngine'],
 'JobEngine':['SharedModels','StorageEngine'],
 'ServerCore':['SharedModels','StorageEngine','MediaIngestion','MediaEngine','JobEngine','VideoEngine','VisionEngine','EventEngine']}
targets={**libs, 'Server':['ServerCore'], 'MediaAnalyzer':['VideoEngine','VisionEngine','GamePluginKit','SharedModels'], 'Highlighter':['SharedModels'], 'CoreTests':['StorageEngine','MediaIngestion','JobEngine','EventEngine','ClipEngine','GamePluginKit','VideoEngine'], 'ServerTests':['ServerCore']}
product_names={'Server':'highlighter-server','MediaAnalyzer':'media-analyzer','Highlighter':'Highlighter'}
project_settings={'SWIFT_VERSION':'6.0','MACOSX_DEPLOYMENT_TARGET':'14.0','CLANG_ENABLE_MODULES':'YES','SWIFT_STRICT_CONCURRENCY':'complete','ENABLE_USER_SCRIPT_SANDBOXING':'YES','CODE_SIGNING_ALLOWED':'NO','SWIFT_INCLUDE_PATHS':'$(SRCROOT)/Sources/CSQLite','SWIFT_OPTIMIZATION_LEVEL':'-Onone','DEBUG_INFORMATION_FORMAT':'dwarf','ENABLE_TESTABILITY':'YES','ONLY_ACTIVE_ARCH':'YES'}
project_configs=[]
for mode in ['Debug','Release']:
 settings=project_settings.copy()
 if mode=='Release': settings.update(SWIFT_OPTIMIZATION_LEVEL='-O',ENABLE_TESTABILITY='NO',DEBUG_INFORMATION_FORMAT='dwarf-with-dsym')
 project_configs.append(add('Project'+mode,isa='XCBuildConfiguration',name=mode,buildSettings=settings))
project_list=add('ProjectConfigs',isa='XCConfigurationList',buildConfigurations=project_configs,defaultConfigurationIsVisible='0',defaultConfigurationName='Debug')
package=add('VaporPackage',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/vapor/vapor.git',requirement={'kind':'upToNextMajorVersion','minimumVersion':'4.121.0'})
tls_package=add('NIOSSLPackage',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/apple/swift-nio-ssl.git',requirement={'kind':'upToNextMajorVersion','minimumVersion':'2.37.8'})
passkeys_package=add('WebAuthnPackage',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/swift-server/swift-webauthn.git',requirement={'kind':'exactVersion','version':'1.0.0-beta.4'})
cbor_package=add('CBORPackage',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/brokenhandsio/swift-cbor.git',requirement={'kind':'upToNextMajorVersion','minimumVersion':'1.0.0-rc.1'})
sparkle_package=add('SparklePackage',isa='XCRemoteSwiftPackageReference',repositoryURL='https://github.com/sparkle-project/Sparkle',requirement={'kind':'exactVersion','version':'2.10.1'})
products=[]; groups=[]; target_ids=[]
def closure(name):
 out=[]
 def visit(n):
  for dep in targets[n]:
   visit(dep)
   if dep not in out: out.append(dep)
 visit(name); return out
for name,deps in targets.items():
 islib=name in libs; istest=name.endswith('Tests'); isapp=name=='Highlighter'
 product=product_names.get(name,name)
 ext='.framework' if islib else '.xctest' if istest else '.app' if isapp else ''
 filetype='wrapper.framework' if islib else 'wrapper.cfbundle' if istest else 'wrapper.application' if isapp else 'compiled.mach-o.executable'
 ref=add(name+'Product',isa='PBXFileReference',explicitFileType=filetype,path=product+ext,sourceTree='BUILT_PRODUCTS_DIR'); products.append(ref)
 path='Apps/AppleClient' if isapp else 'Tests/'+name if istest else 'Sources/'+name
 files=[]; source_build=[]
 for file in sorted((root/path).glob('*.swift')):
  relative_path=str(file.relative_to(root))
  fileref=add(name+relative_path,isa='PBXFileReference',lastKnownFileType='sourcecode.swift',path=relative_path,sourceTree='SOURCE_ROOT'); files.append(fileref)
  source_build.append(add(name+relative_path+'Build',isa='PBXBuildFile',fileRef=fileref))
 groups.append(add(name+'Group',isa='PBXGroup',name=name,children=files,sourceTree='<group>'))
 sources=add(name+'Sources',isa='PBXSourcesBuildPhase',buildActionMask='2147483647',files=source_build,runOnlyForDeploymentPostprocessing='0')
 linked=[]
 for dep in closure(name): linked.append(add(name+dep+'Link',isa='PBXBuildFile',fileRef=uid(dep+'Product')))
 packages=[]
 for package_product in (['Vapor','VaporTesting','WebAuthn','CBOR'] if name=='ServerTests' else ['Vapor','NIOSSL','WebAuthn','CBOR'] if name=='ServerCore' else ['Vapor'] if name=='Server' else ['Sparkle'] if isapp else []):
  pd=add(name+package_product+'Pkg',isa='XCSwiftPackageProductDependency',package={'NIOSSL':tls_package,'WebAuthn':passkeys_package,'CBOR':cbor_package,'Sparkle':sparkle_package}.get(package_product,package),productName=package_product); packages.append(pd)
  linked.append(add(name+package_product+'PkgLink',isa='PBXBuildFile',productRef=pd))
 frameworks=add(name+'Frameworks',isa='PBXFrameworksBuildPhase',buildActionMask='2147483647',files=linked,runOnlyForDeploymentPostprocessing='0')
 phases=[sources,frameworks]
 if isapp:
  archive_webui = '''set -eu
if [ "$ACTION" = install ]; then
  /bin/bash "$SRCROOT/Scripts/build-webui-for-archive.sh"
fi
'''
  phases.append(add('ArchiveWebUI',isa='PBXShellScriptBuildPhase',name='Build WebUI for Archive',buildActionMask='2147483647',
                    alwaysOutOfDate='1',files=[],outputPaths=['$(SRCROOT)/WebUI/dist'],runOnlyForDeploymentPostprocessing='0',
                    shellPath='/bin/sh',shellScript=archive_webui))
  webui=add('WebUIBundle',isa='PBXFileReference',lastKnownFileType='folder',path='WebUI/dist',sourceTree='SOURCE_ROOT')
  objects[uid(name+'Group')]['children'].append(webui)
  webui_resource=add('WebUIResource',isa='PBXBuildFile',fileRef=webui)
  app_icon=add('HighlighterIcon',isa='PBXFileReference',lastKnownFileType='folder.iconcomposer.icon',path='Highlighter.icon',sourceTree='SOURCE_ROOT')
  objects[uid(name+'Group')]['children'].append(app_icon)
  app_icon_resource=add('HighlighterIconResource',isa='PBXBuildFile',fileRef=app_icon)
  phases.append(add('HighlighterResources',isa='PBXResourcesBuildPhase',buildActionMask='2147483647',files=[webui_resource,app_icon_resource],runOnlyForDeploymentPostprocessing='0'))
  server_copy=add('EmbeddedServer',isa='PBXBuildFile',fileRef=uid('ServerProduct'),settings={'ATTRIBUTES':['CodeSignOnCopy']})
  phases.append(add('EmbedServer',isa='PBXCopyFilesBuildPhase',name='Embed Server',buildActionMask='2147483647',dstPath='',dstSubfolderSpec='6',files=[server_copy],runOnlyForDeploymentPostprocessing='0'))
  phases.append(add('EmbedNarrator',isa='PBXShellScriptBuildPhase',name='Build and Embed Local Narrator',buildActionMask='2147483647',
                    alwaysOutOfDate='1',files=[],outputPaths=['$(TARGET_BUILD_DIR)/$(WRAPPER_NAME)/Contents/Helpers/CoachingNarrator/highlighter-narrator'],
                    runOnlyForDeploymentPostprocessing='0',shellPath='/bin/bash',shellScript='/bin/bash "$SRCROOT/Scripts/build-coaching-narrator.sh"\n'))
  phases.append(add('EmbedVoiceFinder',isa='PBXShellScriptBuildPhase',name='Build and Embed Voice Finder',buildActionMask='2147483647',
                    alwaysOutOfDate='1',files=[],outputPaths=['$(TARGET_BUILD_DIR)/$(WRAPPER_NAME)/Contents/Helpers/VoiceFinder/highlighter-voices'],
                    runOnlyForDeploymentPostprocessing='0',shellPath='/bin/bash',shellScript='/bin/bash "$SRCROOT/Scripts/build-voice-finder.sh"\n'))
 dependencies=[]
 for dep in deps+(['Server'] if isapp else []):
  proxy=add(name+dep+'Proxy',isa='PBXContainerItemProxy',containerPortal=uid('Project'),proxyType='1',remoteGlobalIDString=uid(dep+'Target'),remoteInfo=dep)
  dependencies.append(add(name+dep+'Dependency',isa='PBXTargetDependency',target=uid(dep+'Target'),targetProxy=proxy))
 configs=[]
 for mode in ['Debug','Release']:
  settings={'PRODUCT_NAME':product,'PRODUCT_BUNDLE_IDENTIFIER':'local.highlighter.'+name.lower(),'SDKROOT':'macosx','SUPPORTED_PLATFORMS':'macosx','SKIP_INSTALL':'YES' if islib or istest else 'NO'}
  if islib: settings.update(MACH_O_TYPE='staticlib',DEFINES_MODULE='YES',GENERATE_INFOPLIST_FILE='YES')
  if istest: settings.update(GENERATE_INFOPLIST_FILE='YES',LD_RUNPATH_SEARCH_PATHS='$(inherited) @loader_path/../Frameworks',OTHER_LDFLAGS='$(inherited) -lsqlite3')
  if not islib and not istest and not isapp: settings.update(OTHER_LDFLAGS='$(inherited) -lsqlite3',LD_RUNPATH_SEARCH_PATHS='$(inherited) @executable_path')
  if isapp:
   settings.update(GENERATE_INFOPLIST_FILE='YES', INFOPLIST_KEY_CFBundleDisplayName='Highlighter',
                   INFOPLIST_FILE='Apps/AppleClient/Info.plist', ENABLE_APP_SANDBOX='NO',
                   ASSETCATALOG_COMPILER_APPICON_NAME='Highlighter', PRODUCT_BUNDLE_IDENTIFIER='com.maxhewett.highlighter',
                   CODE_SIGNING_ALLOWED='YES', CODE_SIGN_STYLE='Automatic', DEVELOPMENT_TEAM='FHXMYC956U',
                   ENABLE_USER_SCRIPT_SANDBOXING='NO',
                   LD_RUNPATH_SEARCH_PATHS='$(inherited) @executable_path/../Frameworks',
                   MARKETING_VERSION='1.0.37', CURRENT_PROJECT_VERSION='311220261634')
   if mode=='Release': settings.update(ENABLE_HARDENED_RUNTIME='YES',ENABLE_USER_SCRIPT_SANDBOXING='NO')
  configs.append(add(name+mode,isa='XCBuildConfiguration',name=mode,buildSettings=settings))
 cl=add(name+'Configs',isa='XCConfigurationList',buildConfigurations=configs,defaultConfigurationIsVisible='0',defaultConfigurationName='Debug')
 pt='com.apple.product-type.framework' if islib else 'com.apple.product-type.bundle.unit-test' if istest else 'com.apple.product-type.application' if isapp else 'com.apple.product-type.tool'
 target_ids.append(add(name+'Target',isa='PBXNativeTarget',name=name,productName=product,productReference=ref,productType=pt,buildConfigurationList=cl,buildPhases=phases,buildRules=[],dependencies=dependencies,packageProductDependencies=packages))
product_group=add('ProductsGroup',isa='PBXGroup',name='Products',children=products,sourceTree='<group>')
main=add('MainGroup',isa='PBXGroup',children=groups+[product_group],sourceTree='<group>')
add('Project',isa='PBXProject',attributes={'BuildIndependentTargetsInParallel':'NO','LastUpgradeCheck':'2630'},buildConfigurationList=project_list,compatibilityVersion='Xcode 14.0',developmentRegion='en',knownRegions=['en','Base'],mainGroup=main,productRefGroup=product_group,projectDirPath='',projectRoot='',targets=target_ids,packageReferences=[package,tls_package,passkeys_package,cbor_package,sparkle_package])
def serialize(v,depth=0):
 if isinstance(v,dict): return '{\n'+''.join('\t'*(depth+1)+json.dumps(str(k))+' = '+serialize(val,depth+1)+';\n' for k,val in v.items())+'\t'*depth+'}'
 if isinstance(v,list): return '('+', '.join(serialize(x,depth) for x in v)+')'
 return json.dumps(str(v))
project=root/'Highlighter.xcodeproj'; project.mkdir(exist_ok=True)
(project/'project.pbxproj').write_text('// !$*UTF8*$!\n'+serialize({'archiveVersion':'1','classes':{},'objectVersion':'56','objects':objects,'rootObject':uid('Project')})+'\n')
schemes=project/'xcshareddata/xcschemes'; schemes.mkdir(parents=True,exist_ok=True)
for name in ['Highlighter','Server','MediaAnalyzer']:
 def ref(n):
  product=product_names.get(n,n)+('.app' if n=='Highlighter' else '.xctest' if n.endswith('Tests') else '')
  return f'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uid(n+"Target")}" BuildableName="{product}" BlueprintName="{n}" ReferencedContainer="container:Highlighter.xcodeproj"/>'
 tests=['CoreTests','ServerTests'] if name=='Server' else []
 (schemes/(name+'.xcscheme')).write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2630" version="1.3"><BuildAction parallelizeBuildables="NO" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">{ref(name)}</BuildActionEntry></BuildActionEntries></BuildAction><TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables>{''.join('<TestableReference skipped="NO">'+ref(t)+'</TestableReference>' for t in tests)}</Testables></TestAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="YES" customWorkingDirectory="$(PROJECT_DIR)" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref(name)}</BuildableProductRunnable></LaunchAction><ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">{ref(name)}</BuildableProductRunnable></ProfileAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>''')
lock=root/'Package.resolved'
if lock.exists():
 target=project/'project.xcworkspace/xcshareddata/swiftpm'; target.mkdir(parents=True,exist_ok=True); shutil.copyfile(lock,target/'Package.resolved')
print('Generated Highlighter.xcodeproj')
