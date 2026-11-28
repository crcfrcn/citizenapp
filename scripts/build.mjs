#!/usr/bin/env node
import {execFileSync} from 'node:child_process';
import {cpSync,existsSync,mkdirSync,mkdtempSync,readFileSync,writeFileSync} from 'node:fs';
import {join,resolve} from 'node:path';

const root=resolve(import.meta.dirname,'..'),[command,platform]=process.argv.slice(2);
if(command!=='compile'||!['android','ios'].includes(platform))throw Error('用法：node scripts/build.mjs compile android|ios');
const flutter=process.env.FLUTTER_ROOT?join(process.env.FLUTTER_ROOT,'bin/flutter'):join(root,'target/cache/flutter/bin/flutter');
const run=(args,cwd)=>execFileSync(flutter,args,{cwd,stdio:'inherit',env:process.env});
const parent=join(root,'target/build');mkdirSync(parent,{recursive:true});
const work=mkdtempSync(join(parent,'tata-')),project=join(work,'project');
cpSync(root,project,{recursive:true,filter:path=>!/(?:^|\/)(?:\.git|target|android|ios|build|\.dart_tool|node_modules)(?:\/|$)/u.test(path)});
run(['create','--platforms=android,ios','--project-name=citizenapp','--org=com.crcfrcn','.'],project);
for(const name of ['android','ios'])for(const [path,contents] of Object.entries(JSON.parse(readFileSync(join(root,name,'inputs.json'),'utf8')).files)){
 const folder=name==='android'?join(project,'android'):join(project,'ios');
 const mapped=name==='android'?path:path.replace('source/','Runner/').replace('project/','Runner.xcodeproj/xcshareddata/xcschemes/');
 const file=join(folder,mapped);mkdirSync(join(file,'..'),{recursive:true});writeFileSync(file,contents);
}
if(platform==='android'){
 const host=join(project,'android/app/src/main/kotlin/com/crcfrcn/citizenapp');mkdirSync(host,{recursive:true});
 for(const [source,dest] of [['main.kt','MainActivity.kt'],['chat.kt','ChatMediaChannel.kt'],['media.kt','SquareMediaChannel.kt']])cpSync(join(root,'android',source),join(host,dest));
 cpSync(join(root,'android/app.gradle.kts'),join(project,'android/app/build.gradle.kts'));
 run(['build','apk','--release','--target-platform','android-arm64'],project);
}else{
 cpSync(join(root,'ios/project.pbxproj'),join(project,'ios/Runner.xcodeproj/project.pbxproj'));
 for(const [source,dest] of [['app.swift','Runner/AppDelegate.swift'],['chat.swift','chat/ChatMediaChannel.swift'],['media.swift','square/SquareMediaChannel.swift']]){const file=join(project,'ios',dest);mkdirSync(join(file,'..'),{recursive:true});cpSync(join(root,'ios',source),file);}
 run(['build','ios','--release','--no-codesign'],project);
}
const artifact=platform==='ios'?join(project,'build/ios/iphoneos/Runner.app'):join(project,'build/app/outputs/flutter-apk/app-release.apk');if(!existsSync(artifact))throw Error('编译产物不存在：'+artifact);
console.log('TATA_COMPILE '+JSON.stringify({work,artifact,signing:platform==='ios'?[{path:'.',entitlements:join(project,'ios/Runner/Runner.entitlements')}]:[],tools:platform==='android'?{adb:join(process.env.ANDROID_HOME,'platform-tools/adb'),apksigner:join(process.env.ANDROID_HOME,'build-tools/36.0.0/apksigner')}:{},environment:platform==='android'?{ANDROID_HOME:process.env.ANDROID_HOME,JAVA_HOME:process.env.JAVA_HOME}:{}}));
