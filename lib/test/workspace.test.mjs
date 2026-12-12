// 验证SDK工作区路径映射、Pub补锁及原锁严格消费。 / Verify the strict consumption of SDK work area path mapping, Pub lock and original lockfile.

import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,writeFileSync,readFileSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {pathToFileURL} from 'node:url';
import {mapSdkSource,preparePackages} from './run.mjs';

function nativeFixture(t,platform='android'){
 const work=mkdtempSync(join(tmpdir(),'citizen-workspace-'));t.after(()=>rmSync(work,{recursive:true,force:true}));
 const root=join(work,'project'),output=join(work,'packages/citizensdk'),chain=join(work,'chain');
 mkdirSync(root);mkdirSync(output,{recursive:true});mkdirSync(join(chain,'crates/protocol/lib'),{recursive:true});
 writeFileSync(join(chain,'crates/protocol/pubspec.yaml'),'name: citizen_protocol\n');writeFileSync(join(chain,'crates/protocol/lib/review.dart'),'library;\n');
 writeFileSync(join(work,'sdk-sources.json'),JSON.stringify({citizensdk:{source:'release',software_version:'2.0.5'}}));
 writeFileSync(join(root,'pubspec.yaml'),'workspace:\n  - user\n  - assets\ndependencies:\n  http: 1.6.0\n');
 for(const name of ['user','assets'])mkdirSync(join(root,name));
 writeFileSync(join(root,'user/pubspec.yaml'),'dependencies:\n  citizen_protocol:\n    path: ../../citizenchain/crates/protocol\n  http: 1.6.0\n');
 writeFileSync(join(root,'assets/pubspec.yaml'),'dependencies:\n  flutter:\n    sdk: flutter\n');
 if(platform==='android'){const folder=join(output,'maven/org/citizen/sdk/citizensdk/2.0.5');mkdirSync(folder,{recursive:true});writeFileSync(join(folder,'citizensdk-2.0.5.aar'),'routing fixture');}
 else {mkdirSync(join(output,'CitizenSDK.xcframework'));writeFileSync(join(output,'CitizenSDK.xcframework/Info.plist'),'routing fixture');}
 return {work,root,output,chain};
}
for(const platform of ['android','ios'])test(platform+'正式原生包与公共协议装配，不创建SDK Dart包',t=>{
 const f=nativeFixture(t,platform),value=mapSdkSource(f.root,'citizensdk',f.output,{chain:f.chain});
 assert.equal(value.version,'2.0.5');assert.equal(value.protocol,join(f.root,'protocol'));
 const member=readFileSync(join(f.root,'user/pubspec.yaml'),'utf8');assert.match(member,/path: ..\/protocol/u);assert.match(member,/http: 1[.]6[.]0/u);
 if(platform==='android')assert.match(readFileSync(join(f.root,'native/citizensdk.properties'),'utf8'),/version=2[.]0[.]5/u);
 else assert.equal(readFileSync(join(f.root,'ios/Frameworks/CitizenSDK.xcframework/Info.plist'),'utf8'),'routing fixture');
 assert.doesNotMatch(readFileSync(join(f.root,'pubspec.yaml'),'utf8'),/citizen_sdk/);
 assert.throws(()=>mapSdkSource(f.root,'missing_sdk',f.output,{chain:f.chain}),/产品身份/);
});

const hosted=(version='1.6.0',url='https://pub.dev')=>'  http:\n    dependency: "direct main"\n    description:\n      name: http\n      sha256: "synthetic-lock-record"\n      url: "'+url+'"\n    source: hosted\n    version: "'+version+'"\n';
const internal='  sdk_core:\n    dependency: transitive\n    description:\n      path: "../packages/sdk/core"\n      relative: true\n    source: path\n    version: "1.0.0"\n';
function packagesFixture(t){
 const work=mkdtempSync(join(tmpdir(),'citizen-packages-'));t.after(()=>rmSync(work,{recursive:true,force:true}));
 const project=join(work,'project'),source=join(work,'packages/sdk'),member=join(source,'core');
 mkdirSync(join(project,'.dart_tool'),{recursive:true});mkdirSync(member,{recursive:true});
 const file=join(project,'pubspec.lock'),before='packages:\n'+hosted()+'sdks:\n  dart: ">=3.8.0"\n';
 writeFileSync(file,before);
 const calls=[],environment={FLUTTER_ROOT:'/existing/flutter'};
 const resolve=(lock='packages:\n'+hosted()+internal,uri=pathToFileURL(member).href)=>{
  writeFileSync(file,lock);
  writeFileSync(join(project,'.dart_tool/package_config.json'),JSON.stringify({configVersion:2,packages:[{name:'sdk_core',rootUri:uri}]}));
 };
 return {work,project,source,file,before,calls,environment,resolve};
}
test('公共包由官方Pub解析补锁，原记录保留后再严格消费',async t=>{
 const f=packagesFixture(t);
 await preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async(command,args,cwd,capture,environment)=>{
  f.calls.push(args);assert.equal(command,'/existing/flutter/bin/flutter');assert.equal(cwd,f.project);assert.equal(environment,f.environment);
  if(f.calls.length===1)f.resolve();
 }});
 assert.deepEqual(f.calls,[['pub','get'],['pub','get','--enforce-lockfile']]);
 assert.match(readFileSync(f.file,'utf8'),/sdk_core:/);
});
for(const [name,change]of [
 ['版本漂移',()=>hosted('1.7.0')],['来源漂移',()=>hosted('1.6.0','https://other.example')],
 ['原记录删除',()=>internal],['新增第三方',()=>hosted()+hosted().replaceAll('http','another')],
])test('公共包补锁拒绝'+name,async t=>{
 const f=packagesFixture(t);let calls=0;
 await assert.rejects(preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
  calls++;f.resolve('packages:\n'+change());
 }}),/原锁记录|非本轮公共包/);
 assert.equal(calls,1);
});
test('新增path包必须属于冻结SDK源码，不能由同名外部路径冒充',async t=>{
 const f=packagesFixture(t);let calls=0;
 await assert.rejects(preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
  calls++;f.resolve(undefined,pathToFileURL(f.project).href);
 }}),/非本轮公共包/);assert.equal(calls,1);
});
test('已有SDK内部包和Pub空行规范化不会重新改锁',async t=>{
 const f=packagesFixture(t);f.resolve();let calls=0;
 await preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
  calls++;if(calls===1)f.resolve('packages:\n'+hosted()+'\n'+internal);
 }});assert.equal(calls,2);
});
test('Pub解析或严格锁验收失败原样返回',async t=>{
 for(const stage of [1,2]){
  const f=packagesFixture(t),failure=Error('合成Pub失败');let calls=0;
  await assert.rejects(preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
   calls++;if(calls===stage)throw failure;f.resolve();
  }}),error=>error===failure);assert.equal(calls,stage);
 }
});

test('正式锁没有SDK记录时，官方Pub生成顶层SDK及内部包path锁且保留第三方',async t=>{
 const f=packagesFixture(t);
 const sdk='  citizen_sdk:\n    dependency: "direct main"\n    description:\n      path: "'+f.source+'"\n      relative: false\n    source: path\n    version: "2.0.0"\n';
 let calls=0;
 await preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
  calls++;
  if(calls===1){
   f.resolve('packages:\n'+hosted()+sdk+internal);
   writeFileSync(join(f.project,'.dart_tool/package_config.json'),JSON.stringify({packages:[
    {name:'citizen_sdk',rootUri:pathToFileURL(f.source).href},
    {name:'sdk_core',rootUri:pathToFileURL(join(f.source,'core')).href}
   ]}));
  }
 }});
 assert.equal(calls,2);
 const result=readFileSync(f.file,'utf8');
 assert.ok(result.includes(hosted()));
 assert.match(result,/citizen_sdk:/);
 assert.doesNotMatch(result,/resolved-ref:|source: git/);
});


test('Isar 生成文件保留生成器标记和对应的模型入口',()=>{
 for(const name of ['chat','social','user']){
  const file=new URL(`../../storage/lib/${name}.g.dart`,import.meta.url);
  const generated=readFileSync(file,'utf8');
  assert.match(generated,/^\/\/ GENERATED CODE - DO NOT MODIFY BY HAND\r?\n/u,file.pathname);
  assert.ok(generated.split(/\r?\n/u).includes(`part of '${name}.dart';`),file.pathname);
  const usesExperimentalIndex = /\b(?:getByIndex|putByIndex|deleteByIndex)\w*\(/u.test(generated);
  const hasScopedAnnotation = /^\/\/ ignore_for_file: experimental_member_use\r?$/mu.test(generated);
  assert.equal(hasScopedAnnotation, usesExperimentalIndex, file.pathname);
 }
 const build=readFileSync(new URL('../../scripts/build.mjs',import.meta.url),'utf8');
 assert.doesNotMatch(build,/generatedHeaders|为明确的第一方生成输出写入职责简介/u);
});


test('拒绝旧SDK Dart依赖及未知来源回执',t=>{
 const f=nativeFixture(t);writeFileSync(join(f.root,'user/pubspec.yaml'),'dependencies:\n  citizen_sdk: any\n');
 assert.throws(()=>mapSdkSource(f.root,'citizensdk',f.output,{chain:f.chain}),/不能继续声明/u);
 const other=nativeFixture(t);writeFileSync(join(other.work,'sdk-sources.json'),JSON.stringify({citizensdk:{source:'head',software_version:'2.0.5'}}));
 assert.throws(()=>mapSdkSource(other.root,'citizensdk',other.output,{chain:other.chain}),/SDK版本回执/u);
});
