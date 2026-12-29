#!/usr/bin/env node
// 原件保持平铺；仅在build装配与编译，安装结束后释放锁，保留原任务记录规则。 / The original remains tiled; only in build assembly and compilation, release the lock after installation, and retain the original task record rules.
import {spawnSync,execFileSync} from 'node:child_process';
import {cpSync,existsSync,mkdirSync,readFileSync,writeFileSync,readdirSync,lstatSync,openSync,closeSync,unlinkSync} from 'node:fs';
import {join,resolve,relative,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {prepareBundledResources,appThemeColor,prepareLanguages,prepareNativeLaunchScreen,verifyAppIcons,prepareSDK,mapSdkSource} from '../lib/test/run.mjs';

// 随包脚本必须在普通工程中按原锁生成，并先通过真实桥接回归。 / The package script must be generated according to the original lockfile in the general project, and first through the real bridge regression testing.
export async function prepareTopup(project,{environment=process.env,execute}={}){
 if(typeof execute!=='function')throw Error('付款资源准备缺少产品执行器');
 await prepareBundledResources(project,{environment,execute});
 await execute(process.execPath,['--test',join(project,'topup/test/bridge.test.mjs')],project,false,
  {...environment,WORK:dirname(project),CITIZENAPP_TEST_ROOT:project},'付款脚本验收');
}

// 比对真正交付的包内资源；禁止把项目目录中的正确脚本当成最终包已正确。 / Compare with the in-package resources that are actually delivered; it is forbidden to treat the correct script in the project directory as the final package.
export function verifyTopupArtifact(project,artifact,platform){
 const expected=readFileSync(join(project,'topup/web/metamask.js'));
 const actual=platform==='ios'?readFileSync(join(artifact,'Frameworks/App.framework/flutter_assets/packages/citizen_topup/web/metamask.js')):
  execFileSync('/usr/bin/unzip',['-p',artifact,'assets/flutter_assets/packages/citizen_topup/web/metamask.js'],{maxBuffer:4*1024*1024});
 if(!expected.length||!expected.equals(actual))throw Error('最终包内付款脚本与本轮已验收脚本不一致');
}

export function compileOptions(args, environment = process.env) {
 const [command, platform, flag] = args;
 if (command !== 'compile' || !['android', 'ios'].includes(platform) ||
     args.length > 3 || (flag !== undefined && flag !== '--diagnostics')) {
  throw Error('用法：node scripts/build.mjs compile android|ios [--diagnostics]');
 }
 const diagnostics = flag === '--diagnostics';
 if (diagnostics && environment.GITHUB_ACTIONS === 'true') throw Error('塔塔自动化不接受本机诊断参数');
 return {platform, diagnostics};
}

export function flutterBuildArguments({platform, diagnostics}, environment) {
 const args = platform === 'android'
  ? ['build', 'apk', '--release', '--target-platform', 'android-arm64']
  : ['build', 'ios', '--no-pub', '--release', '--no-codesign'];
 if (environment.GITHUB_ACTIONS === 'true') {
  args.push('--build-name', environment.CITIZENAPP_VERSION, '--build-number', environment.GITHUB_RUN_NUMBER);
 }
 if (diagnostics) args.push('--dart-define=CITIZENAPP_DIAGNOSTICS=true');
 return args;
}

async function compile(options){
const {platform} = options;
const root=resolve(import.meta.dirname,'..'),tool='/Users/rhett/tataku';
const project=join(root,'build',platform),env={...process.env,FLUTTER_ROOT:join(tool,'flutter'),ESBUILD_BIN:process.env.ESBUILD_BIN||join(tool,'node/bin/esbuild'),GEM_HOME:join(tool,'cocoapods'),CARGO_HOME:join(tool,'rust/cargo'),RUSTUP_HOME:join(tool,'rust/rustup'),RUSTUP_TOOLCHAIN:'1.97.1',CARGO_PROFILE_RELEASE_STRIP:'none',JAVA_HOME:join(tool,'java'),ANDROID_HOME:join(tool,'android'),DEVELOPER_DIR:join(tool,'Xcode.app/Contents/Developer'),PATH:join(tool,'bin')+':'+process.env.PATH},flutter=join(tool,'flutter/bin/flutter');
const put=(p,s)=>{mkdirSync(dirname(p),{recursive:true});writeFileSync(p,s);},copy=(a,b)=>{mkdirSync(dirname(b),{recursive:true});cpSync(a,b,{recursive:true});},run=(cmd,args,cwd=project,extra={},capture=false)=>{const r=spawnSync(cmd,args,{cwd,env:{...env,...extra},encoding:'utf8',maxBuffer:64*1024*1024,stdio:capture?['ignore','pipe','inherit']:['ignore',1,2]});if(r.error)throw r.error;if(r.status!==0){if(r.stderr)writeFileSync(join(project,'build-error.log'),r.stderr);throw Error(cmd+'退出码：'+r.status+(r.stderr?'\n'+r.stderr.slice(-10000):''));}return r.stdout?.trim();};
mkdirSync(join(root,'build'),{recursive:true});const marker=join(root,'build',platform+'.lock'),lock=openSync(marker,'wx');
try{
 if(existsSync(project))throw Error('工程现场已存在，拒绝覆盖：'+project);mkdirSync(project);const sdk=await prepareSDK({root,work:project,environment:{...env,PLATFORM:platform}});
 copy(join(root,'pubspec.yaml'),join(project,'pubspec.yaml'));run(flutter,['create','--platforms='+platform,'--project-name=citizenapp','--org=com.crcfrcn','--empty','--no-pub','.']);
 for(const name of readdirSync(root))if(!['.git','target','build','android','ios','.dart_tool','.idea'].includes(name))copy(join(root,name),join(project,name));mapSdkSource(project,sdk.name,sdk.output);
 await prepareLanguages(project,{environment:env,execute:async(cmd,args,cwd)=>run(cmd,args,cwd)});
 const originalLock=readFileSync(join(project,'pubspec.lock'),'utf8'),records=s=>s.replace(/^  (?:citizen_sdk|citizen_protocol|language):\n(?: {4}.*\n)*/gm,'').split(/\r?\n/).filter(l=>l.trim()).join('\n');run(flutter,['pub','get','--offline']);if(records(readFileSync(join(project,'pubspec.lock'),'utf8'))!==records(originalLock))throw Error('本机SDK路径解析改变了其他锁定依赖');run(flutter,['pub','get','--offline','--enforce-lockfile']);
 verifyAppIcons(project,{source:root,flutterRoot:join(tool,'flutter')});
 await prepareTopup(project,{environment:env,execute:async(cmd,args,cwd,_sensitive,environment)=>run(cmd,args,cwd,environment)});
 const native=join(project,platform),inputs=JSON.parse(readFileSync(join(root,platform,'inputs.json'),'utf8')).files;for(const [name,text]of Object.entries(inputs)){const mapped=platform==='android'?name:name.replace('source/Info.plist','Runner/Info.plist').replace('project/Runner.xcscheme','Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme');put(join(native,mapped),text);}
 const chain=resolve(root,'../citizenchain'),paper=readFileSync(join(chain,'CitizenChainWhitepaper.md'),'utf8').replace(/\.\/assets\/icons\/([A-Za-z0-9._-]+\.svg)/g,(_,name)=>'data:image/svg+xml;base64,'+readFileSync(join(chain,'assets','icons',name)).toString('base64'));put(join(project,'assets/documents/whitepaper.md'),paper);
 const rust=join(project,'native/rust'),mls=join(project,'chat/mls/Cargo.toml'),triple=platform==='ios'?'aarch64-apple-ios':'aarch64-linux-android',ndk=join(tool,'android/ndk/28.2.13676358/toolchains/llvm/prebuilt/darwin-x86_64/bin'),extra={CARGO_TARGET_DIR:rust,IPHONEOS_DEPLOYMENT_TARGET:'16.0',...platform==='android'?{CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER:join(ndk,'aarch64-linux-android24-clang'),CC_aarch64_linux_android:join(ndk,'aarch64-linux-android24-clang'),AR_aarch64_linux_android:join(ndk,'llvm-ar')}:{}};run('cargo',['build','--locked','--release','--manifest-path',mls,'--target',triple],project,extra);
 const logo=join(root,'assets/logo');
 if(platform==='android'){const generated=join(native,'app/src/main/kotlin/com/crcfrcn/citizenapp/MainActivity.kt');if(existsSync(generated))unlinkSync(generated);const settings=join(native,'settings.gradle.kts');put(settings,readFileSync(settings,'utf8').replace(/id\("com.android.application"\) version "[^"]+"/,'id("com.android.application") version "9.0.1"').replace(/id\("org.jetbrains.kotlin.android"\) version "[^"]+"/,'id("org.jetbrains.kotlin.android") version "2.2.20"'));const wrapper=join(native,'gradle/wrapper/gradle-wrapper.properties');put(wrapper,readFileSync(wrapper,'utf8').replace(/gradle-[0-9.]+-all.zip/,'gradle-9.1.0-bin.zip'));put(join(native,'app/build.gradle.kts'),readFileSync(join(root,'android/app.gradle.kts'),'utf8').replace('    id("org.jetbrains.kotlin.android")','').replace('namespace = "com.crcfrcn.citizenapp"','namespace = "com.crcfrcn.citizenapp"\n    sourceSets.getByName("main").manifest.srcFile("AndroidManifest.xml")'));for(const [src,dst]of [['main.kt','app/MainActivity.kt'],['chat.kt','app/ChatMediaChannel.kt'],['media.kt','square/SquareMediaChannel.kt'],['tests.kt','tests/Tests.kt']])copy(join(root,'android',src),join(native,dst));copy(join(rust,triple,'release/libmls.so'),join(native,'app/src/main/jniLibs/arm64-v8a/libmls.so'));put(join(native,'app/src/main/res/values/strings.xml'),'<resources><string name="app_name">公民</string></resources>');put(join(native,'app/src/main/res/xml/network_security_config.xml'),'<network-security-config><base-config cleartextTrafficPermitted="false" /></network-security-config>');
  const res=join(native,'app/src/main/res');
  const adaptive='<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android"><background android:drawable="@color/ic_launcher_background"/><foreground android:drawable="@mipmap/ic_launcher_foreground"/></adaptive-icon>';
  put(join(res,'values/colors.xml'),'<resources><color name="ic_launcher_background">'+appThemeColor(root)+'</color></resources>');
  for (const name of ['ic_launcher','ic_launcher_round']) {
   put(join(res,'mipmap-anydpi-v26',name+'.xml'),adaptive);
  }
  for (const [density,icon,foreground] of [['mdpi',48,108],['hdpi',72,162],['xhdpi',96,216],['xxhdpi',144,324],['xxxhdpi',192,432]]) {
   const mipmap=join(res,'mipmap-'+density);
   for (const name of ['ic_launcher','ic_launcher_round']) copy(join(logo,'icon'+icon+'.png'),join(mipmap,name+'.png'));
   copy(join(logo,'foreground'+foreground+'.png'),join(mipmap,'ic_launcher_foreground.png'));
  }
  prepareNativeLaunchScreen(native,platform,logo);
 }
 else{copy(join(root,'ios/project.pbxproj'),join(native,'Runner.xcodeproj/project.pbxproj'));for(const [src,dst]of [['app.swift','source/AppDelegate.swift'],['chat.swift','chat/ChatMediaChannel.swift'],['media.swift','square/SquareMediaChannel.swift'],['tests.swift','tests/RunnerTests.swift'],['ui.swift','tests/RunnerUITests.swift']])copy(join(root,'ios',src),join(native,dst));copy(join(root,'ios/Podfile.lock'),join(native,'Podfile.lock'));put(join(native,'Runner/Runner.entitlements'),'<?xml version="1.0"?><plist version="1.0"><dict><key>aps-environment</key><string>$(APS_ENVIRONMENT)</string></dict></plist>');const icons=JSON.parse(readFileSync(join(native,'Runner/Assets.xcassets/AppIcon.appiconset/Contents.json'),'utf8'));for(const image of icons.images)if(image.filename)copy(join(root,'assets/logo/icon'+Math.round(parseFloat(image.size)*parseFloat(image.scale))+'.png'),join(native,'Runner/Assets.xcassets/AppIcon.appiconset',image.filename));
  prepareNativeLaunchScreen(native,platform,logo);
 }
 if(platform==='ios'){const frame=join(project,'native/MLS.framework');copy(join(project,'chat/mls/mls.h'),join(frame,'Headers/mls.h'));put(join(frame,'Modules/module.modulemap'),'framework module MLS { umbrella header "mls.h" export * module * { export * } }\n');copy(join(rust,triple,'release/libmls.dylib'),join(frame,'MLS'));put(join(frame,'Info.plist'),JSON.stringify({CFBundleExecutable:'MLS',CFBundleIdentifier:'org.citizen.mls',CFBundlePackageType:'FMWK',CFBundleVersion:'1.0.0',MinimumOSVersion:'16.0'}));run('/usr/bin/plutil',['-convert','xml1',join(frame,'Info.plist')]);run('/usr/bin/install_name_tool',['-id','@rpath/MLS.framework/MLS',join(frame,'MLS')]);run('/usr/bin/xcrun',['xcodebuild','-create-xcframework','-framework',frame,'-output',join(native,'Frameworks/MLS.xcframework')]);}
 run(flutter, flutterBuildArguments(options, env));
 const artifact=join(project,'build',platform==='android'?'app/outputs/flutter-apk/app-release.apk':'ios/iphoneos/Runner.app');if(!existsSync(artifact))throw Error('缺少编译产物：'+artifact);
 verifyTopupArtifact(project,artifact,platform);
 const signing=[],visit=dir=>{for(const name of readdirSync(dir)){const file=join(dir,name),info=lstatSync(file);if(info.isSymbolicLink())continue;if(info.isDirectory())visit(file);if(/\.(framework|dylib|appex)$/.test(name))signing.push({path:relative(artifact,file),entitlements:null});}};if(platform==='ios'){visit(artifact);signing.push({path:'.',entitlements:join(native,'Runner/Runner.entitlements')});}
 const android=join(tool,'android'),tools=platform==='android'?{adb:join(android,'platform-tools/adb'),apksigner:join(android,'build-tools/36.0.0/apksigner')}:{},environment=platform==='android'?{ANDROID_HOME:android,JAVA_HOME:env.JAVA_HOME}:{};
 console.log('TATA_COMPILE '+JSON.stringify({work:project,artifact,signing,tools,environment}));for await(const chunk of process.stdin){}
}finally{
 closeSync(lock);unlinkSync(marker);
}
// 安装器消费已签名产物后，后续清理仅限本轮build现场。 / After the installer consumes signed artifacts, the subsequent cleaning is limited to this round of build workspace.

}
if(process.argv[1]&&resolve(process.argv[1])===fileURLToPath(import.meta.url)){
 await compile(compileOptions(process.argv.slice(2)));
}
