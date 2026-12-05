// 验证SDK工作区路径映射、Pub补锁及原锁严格消费。 / Verify the strict consumption of SDK work area path mapping, Pub lock and original lockfile.

import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,writeFileSync,readFileSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {pathToFileURL} from 'node:url';
import {mapSdkSource,preparePackages} from './run.mjs';

test('SDK路径同时映射根与所有真实消费者，不修改其它依赖',t=>{
 const root=mkdtempSync(join(tmpdir(),'citizen-workspace-'));t.after(()=>rmSync(root,{recursive:true,force:true}));
 const output=join(root,'sdk');mkdirSync(join(output,'lib'),{recursive:true});writeFileSync(join(output,'pubspec.yaml'),'name: citizen_sdk');writeFileSync(join(output,'lib/citizen_sdk.dart'),'');
 const sdk='  citizen_sdk:\n    git:\n      url: https://github.com/crcfrcn/citizensdk.git\n      ref: main\n';
 writeFileSync(join(root,'pubspec.yaml'),'workspace:\n  - user\n  - assets\ndependencies:\n'+sdk+'  http: 1.6.0\n');
 for(const member of ['user','assets'])mkdirSync(join(root,member));
 writeFileSync(join(root,'user/pubspec.yaml'),'dependencies:\n'+sdk+'  http: 1.6.0\n');
 writeFileSync(join(root,'assets/pubspec.yaml'),'dependencies:\n  flutter:\n    sdk: flutter\n');
 assert.equal(mapSdkSource(root,'citizen_sdk',output),2);
 for(const member of ['', 'user']){const text=readFileSync(join(root,member,'pubspec.yaml'),'utf8');assert.ok(text.includes('path: '+output));assert.doesNotMatch(text,/git:/);assert.match(text,/http: 1.6.0/);}
 assert.doesNotMatch(readFileSync(join(root,'assets/pubspec.yaml'),'utf8'),/citizen_sdk/);
 assert.throws(()=>mapSdkSource(root,'missing_sdk',output),/没有声明SDK/);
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
test('SDK拆包由官方Pub解析补锁，原记录保留后再严格消费',async t=>{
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
])test('SDK补锁拒绝'+name,async t=>{
 const f=packagesFixture(t);let calls=0;
 await assert.rejects(preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
  calls++;f.resolve('packages:\n'+change());
 }}),/原锁记录|非SDK源码包/);
 assert.equal(calls,1);
});
test('新增path包必须属于冻结SDK源码，不能由同名外部路径冒充',async t=>{
 const f=packagesFixture(t);let calls=0;
 await assert.rejects(preparePackages(f.project,{sources:[f.source],environment:f.environment,execute:async()=>{
  calls++;f.resolve(undefined,pathToFileURL(f.project).href);
 }}),/非SDK源码包/);assert.equal(calls,1);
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


test('生成器通过原生配置声明生成API注解，编译不再改写生成文件',()=>{
 const configuration=readFileSync(new URL('../../storage/build.yaml',import.meta.url),'utf8');
 assert.match(configuration,/source_gen:combining_builder:/u);
 assert.match(configuration,/preamble: \|\s*\/\/ ignore_for_file: experimental_member_use/u);
 const build=readFileSync(new URL('../../scripts/build.mjs',import.meta.url),'utf8');
 assert.doesNotMatch(build,/generatedHeaders|为明确的第一方生成输出写入职责简介/u);
});


test('原生SDK正式包不伪装成Dart包，根和子包声明保持原样',t=>{
 const root=mkdtempSync(join(tmpdir(),'citizen-native-sdk-'));t.after(()=>rmSync(root,{recursive:true,force:true}));
 const declaration='workspace:\n  - user\ndependencies:\n  citizen_sdk: any\n';writeFileSync(join(root,'pubspec.yaml'),declaration);
 for(const platform of ['android','ios']){const output=join(root,platform);mkdirSync(output);assert.throws(()=>mapSdkSource(root,'citizen_sdk',output),error=>error.code==='SDK_FLUTTER_INPUT'&&/原生发行包/.test(error.message));assert.equal(readFileSync(join(root,'pubspec.yaml'),'utf8'),declaration);}
});
