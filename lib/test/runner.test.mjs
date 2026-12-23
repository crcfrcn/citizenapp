// 验证测试发现、报告完整性、设备参数及锁定付款依赖补丁边界。 / Verify test findings, report integrity, device parameters and pinned payment dependency patch boundaries.

import {prepareTests,prepareWallet,appThemeColor} from './run.mjs';
import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtempSync,mkdirSync,statSync,writeFileSync,readFileSync,rmSync,chmodSync,realpathSync,existsSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join,dirname} from 'node:path';
import {fileURLToPath} from 'node:url';
import {buildTests,packageRoots,testFiles,verifyReport,testPlan,verifyAndroidReport,verifyAppleReport,verifyMetrics,deviceTests,hostTests} from './run.mjs';

import {describeAction,testSuites} from '../../scripts/config.mjs';

function fixture(t){const root=mkdtempSync(join(tmpdir(),'citizen-discovery-'));t.after(()=>rmSync(root,{recursive:true,force:true}));return realpathSync(root);}

test('Android 桌面与外部入口复用唯一主界面',()=>{
 const inputs=JSON.parse(readFileSync(new URL('../../android/inputs.json',import.meta.url),'utf8'));
 const manifest=inputs.files['app/AndroidManifest.xml'];
 const main=manifest.match(/<activity\b(?=[^>]*\bandroid:name="\.MainActivity")[^>]*>[\s\S]*?<\/activity>/u)?.[0];
 assert.ok(main);
 assert.match(main,/\bandroid:launchMode="singleTask"/u);
 assert.match(main,/\bandroid:documentLaunchMode="never"/u);
 assert.match(main,/android\.intent\.category\.LAUNCHER/u);
 assert.match(main,/android:scheme="citizenapp"\s+android:host="topup"/u);
});

// 模拟上游模块形状验证补丁拒绝边界；付款真实执行行为由bridge测试加载本轮SDK覆盖。 / Simulate the upstream module shape verification patch rejects the boundary; the real execution behavior of payment is covered by the bridge test loading this round of SDK.
function walletFixture(t,{version='1.2.0',change=source=>source}={}){
 const assets=fixture(t),sdk=join(assets,'node_modules/@metamask/connect-multichain');
 const file=join(sdk,'dist/browser/es/connect-multichain.mjs');mkdirSync(join(file,'..'),{recursive:true});
 writeFileSync(join(sdk,'package.json'),JSON.stringify({version}));
 const source=change('before\n      request(payload, options) {\n            const timeout = setTimeout(() => {\n              this.rejectRequest(request.id, new TransportTimeoutError());\n            }, this.options.requestTimeout);\n      }\n      onNotification(callback) {\nafter');
 writeFileSync(file,source);return {assets,file,source};
}
test('付款补丁仅写入隔离模块的指定超时位置，重复应用拒绝且不再写入',t=>{
 const f=walletFixture(t);prepareWallet(f.assets);const fixed=readFileSync(f.file,'utf8');
 assert.ok(fixed.includes('request.method === "wallet_invokeMethod" && request.params?.request?.method === "eth_sendTransaction"'));
 assert.ok(fixed.startsWith('before\n')&&fixed.endsWith('\nafter'));
 assert.equal(fixed.split('this.rejectRequest(request.id, new TransportTimeoutError());').length,2);
 assert.throws(()=>prepareWallet(f.assets),/已应用/);assert.equal(readFileSync(f.file,'utf8'),fixed);
});
test('付款补丁拒绝非锁定版本、缺失、重复和改变的目标，不留下部分修改',t=>{
 const cases=[{version:'1.2.1'},{change:s=>s.replace('request(payload, options)','request(other)')},
  {change:s=>s+s},{change:s=>s.replace('this.rejectRequest(request.id, new TransportTimeoutError());','changed();')},
  {change:s=>s.replace('this.rejectRequest(request.id, new TransportTimeoutError());','this.rejectRequest(request.id, new TransportTimeoutError());\n              this.rejectRequest(request.id, new TransportTimeoutError());')}];
 for(const options of cases){const f=walletFixture(t,options);assert.throws(()=>prepareWallet(f.assets),/付款补丁/);assert.equal(readFileSync(f.file,'utf8'),f.source);}
});
test('付款补丁禁止修改正式检出的node_modules',()=>{
 assert.throws(()=>prepareWallet(new URL('../../topup/web',import.meta.url).pathname),/隔离工程/);
});
test('workspace每包只发现所属test，辅助文件和其它源码不登记',t=>{
 const root=fixture(t);writeFileSync(join(root,'pubspec.yaml'),"workspace:\n  - user\n  - '8964'\n");
 for(const owner of ['','user','8964']){const path=join(root,owner,owner?'test':'lib/test');mkdirSync(path,{recursive:true});writeFileSync(join(path,'case_test.dart'),'');writeFileSync(join(path,'fixture.dart'),'');}
 assert.equal(packageRoots(root).length,3);assert.equal(testFiles(root).length,3);
 mkdirSync(join(root,'user/lib'));writeFileSync(join(root,'user/lib','ignored_test.dart'),'');assert.equal(testFiles(root).length,3);
 rmSync(join(root,'8964/test'),{recursive:true});assert.throws(()=>testFiles(root),/缺少唯一测试目录/);
});
test('重复包声明、漏跑、跳过和失败不能形成全量通过',t=>{
 const root=fixture(t),file=join(root,'report.jsonl'),path=join(root,'case_test.dart');
 writeFileSync(join(root,'pubspec.yaml'),'workspace:\n  - user\n  - user\n');assert.throws(()=>packageRoots(root),/重复/);
 const rows=[{type:'suite',suite:{id:0,path}},{type:'testStart',test:{id:1,suiteID:0}},{type:'testDone',testID:1,result:'success',skipped:false,hidden:false},{type:'done',success:true}];
 const put=()=>writeFileSync(file,rows.map(JSON.stringify).join('\n'));
 put();assert.deepEqual(verifyReport(file,[path]),{files:1,tests:1});assert.throws(()=>verifyReport(file,[path,join(root,'missing_test.dart')]),/漏跑/);
 rows[2].skipped=true;put();assert.throws(()=>verifyReport(file,[path]),/跳过/);rows[2].skipped=false;rows[2].result='error';put();assert.throws(()=>verifyReport(file,[path]),/失败/);
});

test('每个Flutter套件必须有实际用例，隐藏事件不能计数或掩盖失败',t=>{
 const root=fixture(t),file=join(root,'report.jsonl');
 const paths=['first_test.dart','second_test.dart'].map(name=>join(root,name));
 const rows=paths.flatMap((path,id)=>[
  {type:'suite',suite:{id,path}},
  {type:'testStart',test:{id,suiteID:id}},
  {type:'testDone',testID:id,result:'success',skipped:false,hidden:id===1},
 ]);
 const put=()=>writeFileSync(file,[...rows,{type:'done',success:true}].map(JSON.stringify).join('\n'));
 put();assert.throws(()=>verifyReport(file,paths),/漏跑/);
 rows.push({type:'testStart',test:{id:2,suiteID:1}},{type:'testDone',testID:2,result:'success',skipped:false,hidden:false});
 put();assert.deepEqual(verifyReport(file,paths),{files:2,tests:2});
 rows[5].result='error';put();assert.throws(()=>verifyReport(file,paths),/失败/);
});

test('设备输入在启动前拒绝缺设备、未知组、重复参数与未声明输入',t=>{
 const root=fixture(t),environment={WORK:root};
 assert.deepEqual(testPlan(['host'],environment),{suite:'host',work:root});
 for(const args of [['native','android','--device','isolated','--component','sample.test/Runner','--fixture','x;echo.mp4'],['native','android','--device','x,platform=other','--component','sample.test/Runner'],['other'],['host','ios'],['e2e','ios'],['native','android','--device','isolated'],['compile','ios','--scope','unknown'],['compile','ios','--scope','ui','--scope','unit'],['e2e','ios','--anything','yes']])assert.throws(()=>testPlan(args,environment));
 const artifact=join(root,'tests.xctestrun');writeFileSync(artifact,'');
 const plan=testPlan(['e2e','ios','--device','isolated','--artifact',artifact],environment);
 assert.deepEqual(plan.cases,testSuites.ios.e2e);assert.ok(plan.cases.every(id=>id.split('/').length===3&&id.split('/')[2].startsWith('test')));
 assert.throws(()=>describeAction({flow:'test',platform:'ios',inputs:{suite:'compile'}}),/WORK/);
 const action=describeAction({flow:'test',platform:'android',inputs:{work:root,suite:'compile',environment:{GRADLE_BIN:'/existing/gradle'}}});
 assert.deepEqual(action.env,{GRADLE_BIN:'/existing/gradle',WORK:root,PLATFORM:'android'});
 assert.deepEqual(describeAction({flow:'test',platform:'ios',inputs:{work:root,suite:'compile',scope:'ui'}}).args.slice(-4),['compile','ios','--scope','ui']);
});
const androidOutput=(id,code=0)=>{
 const [owner,name]=id.split('#');
 return `INSTRUMENTATION_STATUS: class=${owner}\nINSTRUMENTATION_STATUS: test=${name}\nINSTRUMENTATION_STATUS_CODE: 1\nINSTRUMENTATION_STATUS: class=${owner}\nINSTRUMENTATION_STATUS: test=${name}\nINSTRUMENTATION_STATUS_CODE: ${code}\nINSTRUMENTATION_CODE: -1\n`;
};
test('Android退出码之外核对开始、唯一结束、失败、忽略、漏跑和运行器终态',()=>{
 const expected=['sample.Test#case'];
 assert.equal(verifyAndroidReport(androidOutput(expected[0]),expected).tests,1);
 for(const code of [-1,-2,-3,-4])assert.throws(()=>verifyAndroidReport(androidOutput(expected[0],code),expected));
 for(const output of ['',androidOutput('other.Test#case'),androidOutput(expected[0])+androidOutput(expected[0]),androidOutput(expected[0]).replace('INSTRUMENTATION_CODE: -1','INSTRUMENTATION_FAILED: unavailable')])assert.throws(()=>verifyAndroidReport(output,expected));
});
test('Apple结构化报告拒绝跳过、预期失败、重复、零用例或漏跑',()=>{
 const expected=['RunnerUITests/RunnerUITests/testExample'];
 const row={nodeType:'Test Case',name:'testExample()',nodeIdentifier:'RunnerUITests/testExample()',result:'Passed'};
 const report={testNodes:[{nodeType:'Test Suite',children:[row]}]};
 assert.deepEqual(verifyAppleReport(report,expected),{tests:1});
 for(const result of ['Failed','Skipped','Expected Failure','unknown'])assert.throws(()=>verifyAppleReport({testNodes:[{...row,result}]},expected));
 assert.throws(()=>verifyAppleReport({testNodes:[]},expected));
 assert.throws(()=>verifyAppleReport({testNodes:[row,row]},expected));
 assert.throws(()=>verifyAppleReport(report,[...expected,'RunnerTests/RunnerTests/testMissing']));
});
test('性能必须有真实有效采样，收集成功也不能冒充基线达标',()=>{
 const id='sample.Test#launch',rows=[{test:id,samples:Array.from({length:5},()=>({elapsed_ns:100,pss_kb:42}))}];
 assert.equal(verifyMetrics('android',rows,[id]).assessment,'unassessed');
 for(const data of [[],[...rows,...rows],[{test:id,samples:[]}],[{test:id,samples:Array(5).fill({elapsed_ns:0,pss_kb:42})}]])assert.throws(()=>verifyMetrics('android',data,[id]));
 const apple=[{testIdentifier:'RunnerUITests/testPerformanceLaunch()',testRuns:[{metrics:[{displayName:'App Launch Duration (First Frame)',unitOfMeasurement:'s',measurements:[0.2,0.3]}]}]}];
 assert.equal(verifyMetrics('ios',apple,['RunnerUITests/RunnerUITests/testPerformanceLaunch']).assessment,'unassessed');
 apple[0].testRuns[0].metrics[0].measurements=[];assert.throws(()=>verifyMetrics('ios',apple,['RunnerUITests/RunnerUITests/testPerformanceLaunch']));
});
test('设备编排只消费已准备输入和闭集选择器，拒绝adb成功退出但漏用例',async t=>{
 const root=fixture(t),plan={suite:'e2e',platform:'android',work:root,device:'isolated',component:'sample.test/Runner',cases:['sample.Test#case']},calls=[];
 const execute=async(command,args,cwd,capture)=>{calls.push({command,args,cwd,capture});return androidOutput(plan.cases[0]);};
 assert.equal((await deviceTests(plan,execute,{ADB_BIN:'/installed/adb'})).tests,1);
 assert.deepEqual(calls[0].args,['-s','isolated','shell','am','instrument','-w','-r','-e','class','sample.Test#case','sample.test/Runner']);
 await assert.rejects(deviceTests(plan,async()=> 'INSTRUMENTATION_CODE: -1',{}),/漏跑/);
 const artifact=join(root,'tests.xctestrun');writeFileSync(artifact,'');
 const expected='RunnerUITests/RunnerUITests/testExample',appleCalls=[];
 const appleExecute=async(command,args)=>{appleCalls.push(args);return args[0]==='xcodebuild'?'':JSON.stringify({testNodes:[{nodeType:'Test Case',nodeIdentifier:'RunnerUITests/testExample()',result:'Passed'}]});};
 assert.equal((await deviceTests({...plan,platform:'ios',artifact,cases:[expected]},appleExecute)).tests,1);
 assert.ok(appleCalls[0].includes('-only-testing:'+expected));
 assert.ok(!appleCalls.flat().some(arg=>arg==='test'||arg==='install'||arg==='build'));
});
test('测试编译拒绝正式源码现场及未声明目标，不启动工具',async()=>{
 await assert.rejects(buildTests('unknown'),/未知/);
 await assert.rejects(buildTests('ios',{work:'/nonexistent'}),/独占/);
});


test('真实子进程输出进入Android结果核对，不丢失capture结果',async t=>{
 const root=fixture(t),adb=join(root,'adb'),id='sample.Test#case';
 writeFileSync(adb,"#!/bin/sh\nprintf '%s\\n' '"+androidOutput(id)+"'\n");chmodSync(adb,0o755);
 const result=await deviceTests({platform:'android',suite:'native',work:root,device:'isolated',component:'sample.test/Runner',cases:[id]},undefined,{ADB_BIN:adb});
 assert.equal(result.tests,1);
});


test('设备清单对应所属原生真实测试，原生安全用例完整且每组坐标唯一',()=>{
 for(const [platform,suites] of Object.entries(testSuites)){
  for(const [suite,cases] of Object.entries(suites)){
   assert.equal(new Set(cases).size,cases.length);
   for(const id of cases){
    const owner=platform==='ios'?id.split('/')[1]:id.split('#')[0].split('.').at(-1);
    const method=platform==='ios'?id.split('/')[2]:id.split('#')[1];
    const files=platform==='ios'?{RunnerTests:'tests.swift',RunnerUITests:'ui.swift'}:{AppFlowInstrumentedTest:'tests.kt',PerformanceInstrumentedTest:'tests.kt',SquareMediaChannelInstrumentedTest:'tests.kt',ChatStorageInstrumentedTest:'tests.kt',MlsTransportSecurityInstrumentedTest:'tests.kt',RegistrationRecordSecurityInstrumentedTest:'tests.kt'};
    const source=readFileSync(new URL('../../'+platform+'/'+files[owner],import.meta.url),'utf8');
    assert.match(source,new RegExp('\\bfun'+(platform==='ios'?'c':'')+' '+method+'\\('),platform+' '+suite+' '+method);
   }
  }
 }
 const source=readFileSync(new URL('../../ios/tests.swift',import.meta.url),'utf8');
 const methods=[...source.matchAll(/\bfunc (test\w+)\(/g)].map(match=>'RunnerTests/RunnerTests/'+match[1]);
 assert.deepEqual([...testSuites.ios.native,...testSuites.ios.performance.filter(id=>id.startsWith('RunnerTests/'))].sort(),methods.sort());
});

test('完整iOS缺原锁Pods时明确not_ready，清理本轮标记且不启动工具',async t=>{
 const work=fixture(t);mkdirSync(join(work,'project'));
 await assert.rejects(buildTests('ios',{work,scope:'all',environment:{}}),error=>error.code==='TEST_INPUT'&&error.message.includes('Pods'));
});


test('Android终态必须唯一且是最后一帧，矛盾、重复或悬空状态均拒绝',()=>{
 const id='sample.Test#case',valid=androidOutput(id);
 assert.equal(verifyAndroidReport('INSTRUMENTATION_STATUS: stream=progress\nINSTRUMENTATION_STATUS_CODE: 2\n'+valid,[id]).tests,1);
 for(const tail of ['INSTRUMENTATION_CODE: 0\n','INSTRUMENTATION_CODE: -1\n','INSTRUMENTATION_STATUS: class=other\n','INSTRUMENTATION_RESULT: shortMsg=crash\n'])assert.throws(()=>verifyAndroidReport(valid+tail,[id]));
 assert.throws(()=>verifyAndroidReport(valid.replace('INSTRUMENTATION_CODE: -1','INSTRUMENTATION_STATUS: test=unfinished\nINSTRUMENTATION_CODE: -1'),[id]));
 assert.throws(()=>verifyAndroidReport(valid.replace('INSTRUMENTATION_CODE: -1','INSTRUMENTATION_CODE: 0'),[id]));
});
test('iOS每轮必须齐备声明指标，缺内存、跨运行拼凑、重复和错单位均拒绝',()=>{
 const id='RunnerUITests/RunnerUITests/testPerformanceCreatorEntry';
 const clock={displayName:'Clock Monotonic Time',unitOfMeasurement:'s',measurements:[0.2,0.3]};
 const memory={displayName:'Memory Peak Physical',unitOfMeasurement:'kB',measurements:[100,110]};
 const rows=metrics=>[{testIdentifier:'RunnerUITests/testPerformanceCreatorEntry()',testRuns:[{metrics}]}];
 assert.equal(verifyMetrics('ios',rows([clock,memory]),[id]).assessment,'unassessed');
 for(const metrics of [[clock],[memory],[clock,memory,memory],[clock,{...memory,unitOfMeasurement:'s'}],[clock,{...memory,measurements:[NaN]}],[clock,{...memory,measurements:[0]}]])assert.throws(()=>verifyMetrics('ios',rows(metrics),[id]));
 const mixed=rows([clock]);mixed[0].testRuns.push({metrics:[memory]});assert.throws(()=>verifyMetrics('ios',mixed,[id]));
 assert.throws(()=>verifyMetrics('ios',[...rows([clock,memory]),...rows([clock,memory])],[id]));
});
test('iOS测试编译实际命令按scope选择project或Pods workspace',async t=>{
 for(const scope of ['ui','unit','all']){
  const work=fixture(t),project=join(work,'project'),engine=join(work,'flutter/bin/cache/artifacts/engine/ios-release/Flutter.xcframework');
  for(const directory of ['ios/Runner.xcodeproj','ios/Runner.xcworkspace','ios/Pods'])mkdirSync(join(project,directory),{recursive:true});
  mkdirSync(engine,{recursive:true});writeFileSync(join(project,'ios/Pods/Manifest.lock'),'locked');writeFileSync(join(project,'ios/Podfile.lock'),'locked');
  const calls=[];
  await buildTests('ios',{work,scope,environment:{FLUTTER_ROOT:join(work,'flutter')},execute:async(command,args)=>calls.push({command,args})});
  assert.equal(calls.length,1);const args=calls[0].args;
  const flag=scope==='ui'?'-project':'-workspace';assert.equal(args[args.indexOf(flag)+1],realpathSync(join(project,'ios',scope==='ui'?'Runner.xcodeproj':'Runner.xcworkspace')));
  assert.ok(args.includes('CODE_SIGNING_ALLOWED=NO'));assert.ok(args.includes('build-for-testing'));
 }
});

test('iOS已有Pods但Manifest与交付锁不符时拒绝编译',async t=>{
 const work=fixture(t),project=join(work,'project');mkdirSync(join(project,'ios/Pods'),{recursive:true});
 writeFileSync(join(project,'ios/Pods/Manifest.lock'),'old');writeFileSync(join(project,'ios/Podfile.lock'),'current');
 let invoked=false;
 await assert.rejects(buildTests('ios',{work,scope:'all',environment:{},execute:async()=>{invoked=true;}}),/Pods与交付锁不一致/);
 assert.equal(invoked,false);
});


test('根App只发现lib/test，根test无论文件或目录均拒绝',t=>{
 const root=fixture(t);writeFileSync(join(root,'pubspec.yaml'),'workspace:\n  - user\n');
 for(const path of ['lib/test','user/test']){mkdirSync(join(root,path),{recursive:true});writeFileSync(join(root,path,'case_test.dart'),'');}
 assert.equal(testFiles(root).length,2);
 writeFileSync(join(root,'test'),'forbidden');assert.throws(()=>testFiles(root),/根目录禁止test/);rmSync(join(root,'test'));
 mkdirSync(join(root,'test'));assert.throws(()=>testFiles(root),/根目录禁止test/);
});


test('普通工程测试装配保留正文、同包及跨包相对URI，Node入口仍归lib/test',t=>{
 const root=fixture(t);writeFileSync(join(root,'pubspec.yaml'),'workspace:\n  - user\n');
 mkdirSync(join(root,'lib/test/nested'),{recursive:true});mkdirSync(join(root,'user/test'),{recursive:true});
 writeFileSync(join(root,'user/test/case_test.dart'),'void main() {}');
 writeFileSync(join(root,'lib/test/widget_test.dart'),"import '../../user/test/case_test.dart' as member;\nimport 'nested/helper.dart';\nvoid main() { member.main(); }\n");
 writeFileSync(join(root,'lib/test/nested/helper.dart'),"export '../widget_test.dart';\n");
 writeFileSync(join(root,'lib/test/run.mjs'),'// node entry');
 assert.equal(testFiles(root).length,2);
 prepareTests(root);
 const source=readFileSync(join(root,'test/widget_test.dart'),'utf8');
 assert.ok(source.includes("import '../user/test/case_test.dart' as member;"));
 assert.ok(source.includes("import 'nested/helper.dart';"));assert.ok(source.includes('void main() { member.main(); }'));
 assert.ok(readFileSync(join(root,'test/nested/helper.dart'),'utf8').includes("export '../widget_test.dart';"));
 assert.equal(readFileSync(join(root,'lib/test/run.mjs'),'utf8'),'// node entry');
 assert.ok(!existsSync(join(root,'lib/test/widget_test.dart')));assert.equal(testFiles(root,{assembled:true}).length,2);
 assert.throws(()=>testFiles(root),/根目录禁止test/);assert.throws(()=>prepareTests(root),/普通工程/);
});

test('Android测试先核对原锁、官方config-only准备Release，再编译测试类',async t=>{
 const work=fixture(t);mkdirSync(join(work,'project'));writeFileSync(join(work,'project/pubspec.lock'),'locked');const calls=[];
 const environment={FLUTTER_ROOT:'/existing/flutter',GRADLE_BIN:'/existing/gradle'};
 await buildTests('android',{work,environment,execute:async(command,args)=>calls.push({command,args})});
 assert.deepEqual(calls[0],{command:'/existing/flutter/bin/flutter',args:['pub','get','--enforce-lockfile']});
 assert.deepEqual(calls[1],{command:'/existing/flutter/bin/flutter',args:['build','apk','--config-only','--release','--target-platform','android-arm64']});
 assert.equal(calls[2].command,'/existing/gradle');assert.equal(calls[2].args.includes('--offline'),false);
 const spacing=fixture(t);mkdirSync(join(spacing,'project'));writeFileSync(join(spacing,'project/pubspec.lock'),'locked\n\nrecord');
 await buildTests('android',{work:spacing,environment,execute:async(_,args)=>{if(args[0]==='build')writeFileSync(join(spacing,'project/pubspec.lock'),'locked\nrecord');}});
 assert.ok(calls[2].args.includes(':app:compileReleaseAndroidTestKotlin'));
 const other=fixture(t);mkdirSync(join(other,'project'));writeFileSync(join(other,'project/pubspec.lock'),'locked');
 let gradle=false;
 await assert.rejects(buildTests('android',{work:other,environment,execute:async(command,args)=>{
  if(args[0]==='build')writeFileSync(join(other,'project/pubspec.lock'),'changed');
  if(command==='/existing/gradle')gradle=true;
 }}),/改变了交付原锁/);assert.equal(gradle,false);
});


test('宿主入口通过同版Dart运行官方快照，测试进程直接读取SDK夹具',async t=>{
 const work=fixture(t),project=join(work,'project'),calls=[];
 mkdirSync(join(project,'test'),{recursive:true});mkdirSync(join(project,'user/test'),{recursive:true});
 mkdirSync(join(project,'system/test'),{recursive:true});
 writeFileSync(join(project,'pubspec.yaml'),'workspace:\n  - user\n');
 writeFileSync(join(project,'analysis_options.yaml'),'include: package:flutter_lints/flutter.yaml\n');
 const profile=join(project,'user/test/profile_test.dart');
 for(const file of ['test/root_test.dart','user/test/user_test.dart','user/test/profile_test.dart'])writeFileSync(join(project,file),'');
 const chain=join(work,'chain'),isar=join(work,'isar');
 // 宿主编排只模拟共享包的公开装配边界；真实资源及地区继承由language自身回归。
 const language=join(chain,'crates/language');mkdirSync(join(language,'src'),{recursive:true});
 writeFileSync(join(language,'package.json'),JSON.stringify({name:'language',exports:{'./prepare':'./src/prepare.mjs'}}));
 writeFileSync(join(language,'src/prepare.mjs'),"import {mkdirSync} from 'node:fs'; export async function prepareLanguage({output,flutterRoot,environment,execute}) { mkdirSync(output,{recursive:true}); await execute(flutterRoot+'/bin/flutter',['gen-l10n'],output,environment); return output; }");
 mkdirSync(join(chain,'runtime/genesis/gold'),{recursive:true});
 for(const name of ['permission.json','scale.json'])writeFileSync(join(chain,'runtime/genesis/gold',name),'{}');
 mkdirSync(join(isar,'macos'),{recursive:true});writeFileSync(join(isar,'macos/libisar.dylib'),'仅路径合同合成输入');
 mkdirSync(join(project,'.dart_tool'),{recursive:true});writeFileSync(join(project,'.dart_tool/package_config.json'),JSON.stringify({packages:[{name:'isar_community_flutter_libs',rootUri:isar}]}));
 writeFileSync(join(work,'ffi.dylib'),'仅进程编排合成输入');
 const inputs=join(work,'inputs');mkdirSync(inputs);
 const environment={WORK:work,PLATFORM:'ios',CITIZENCHAIN_ROOT:chain,FLUTTER_ROOT:join(work,'flutter'),CITIZENSDK_TEST_LIBRARY:join(work,'ffi.dylib'),CITIZENSDK_TEST_INPUTS:inputs,CARGO_TARGET_DIR:join(work,'rust')};
 await assert.rejects(hostTests({work},async()=>assert.fail('缺公开头时不得调用工具'),environment),/缺少SDK测试夹具公开头/);
 writeFileSync(join(inputs,'sdk.h'),'/* 合成 SDK 公开头输入 */');
 let exports=0;
 const result=await hostTests({work},async(command,args,cwd,capture,env)=>{
  if(command==='cargo' && args.includes('--metadata-only')){
   exports++;
   assert.equal(cwd,chain);
   assert.equal(capture,true);
   assert.ok(args.includes('--offline') && args.includes('--locked'));
   assert.ok(args.includes('mldsa_interop'));
   return '0x6d6574611000';
  }
  calls.push({command,args,cwd,capture,env});
  if(args[1]==='ffigen'){
   assert.equal(cwd,join(project,'system'));
   const config=readFileSync(args[3],'utf8');
   assert.ok(config.includes('    - '+join(inputs,'sdk.h')+'\n'));
   assert.ok(config.includes('output: '+join(project,'system/test/bind.dart')+'\n'));
   writeFileSync(join(project,'system/test/bind.dart'),'// 合成生成绑定');
  }
  if(args[0]==='analyze')assert.equal(readFileSync(join(project,'system/test/bind.dart'),'utf8'),'// 合成生成绑定');
  if(args[0]==='gen-l10n')assert.equal(cwd,join(project,'language'));
  if(command==='cargo'){
   assert.ok(args.includes('--locked')&&args.includes('aarch64-apple-darwin'));
   const library=join(env.CARGO_TARGET_DIR,'aarch64-apple-darwin/release/libmls.dylib');
   mkdirSync(join(library,'..'),{recursive:true});writeFileSync(library,'MLS夹具');
  }
  if(args[1]==='test'){
   if(process.platform==='darwin')for(const path of ['test','user/test']){
    const bootstrap=readFileSync(join(project,path,'flutter_test_config.dart'),'utf8');
    assert.match(bootstrap,/DynamicLibrary\.open\(Platform\.environment\['CITIZENSDK_TEST_LIBRARY'\]!\);\s+await testMain\(\);/u);
   }
   const output=args[args.indexOf('--file-reporter')+1].slice('json:'.length);
   const files=output===join(work,'flutter-report.jsonl')
    ?testFiles(project,{assembled:true}).filter(file=>file!==profile):[profile];
   assert.deepEqual(args.slice(-files.length),files);
   const rows=[];
   files.forEach((path,id)=>rows.push({type:'suite',suite:{id,path}},{type:'testStart',test:{id,suiteID:id}},{type:'testDone',testID:id,result:'success',skipped:false}));
   rows.push({type:'done',success:true});
   writeFileSync(output,rows.map(JSON.stringify).join('\n'));
  }
 },environment);
 assert.equal(exports,1);
 assert.equal(readFileSync(calls.at(-1).env.CITIZENSDK_OFFBANK_METADATA,'utf8'),'0x6d6574611000\n');
 assert.equal(result.status,'passed');assert.equal(result.files,3);assert.equal(result.tests,7);
 assert.equal(calls.length,process.platform==='darwin'?11:10);
 assert.equal(calls[0].command,join(environment.FLUTTER_ROOT,'bin/cache/dart-sdk/bin/dart'));
 assert.deepEqual(calls[0].args.slice(0,3),['run','ffigen','--config']);
 assert.equal(calls[1].command,join(environment.FLUTTER_ROOT,'bin/flutter'));
 assert.deepEqual(calls[1].args,['gen-l10n']);
 assert.equal(calls[1].cwd,join(project,'language'));
 assert.equal(calls[2].command,process.execPath);assert.equal(calls[2].env.DYLD_INSERT_LIBRARIES,undefined);
 assert.equal(calls[3].command,join(environment.FLUTTER_ROOT,'bin/flutter'));
 assert.equal(calls.at(-1).command,join(environment.FLUTTER_ROOT,'bin/cache/dart-sdk/bin/dart'));
 assert.equal(calls.at(-1).args[0],join(environment.FLUTTER_ROOT,'bin/cache/flutter_tools.snapshot'));
 assert.equal(calls.at(-1).args[1],'test');
 const runs=calls.filter(({args})=>args[1]==='test');
 assert.deepEqual(runs[0].args.slice(-2),testFiles(project,{assembled:true}).filter(file=>file!==profile));
 assert.deepEqual(runs.slice(1).map(({args})=>args[args.indexOf('--name')+1]),
  ['^page ','^data ','^edit ','^list ','^(?!(page|data|edit|list) )']);
 assert.equal(new Set(runs.map(({env})=>env.CITIZENSDK_TEST_WORK_DIR)).size,6);
 assert.equal(calls.at(-1).env.DYLD_INSERT_LIBRARIES,undefined);
 assert.equal(calls.at(-1).env.CITIZENSDK_TEST_LIBRARY,environment.CITIZENSDK_TEST_LIBRARY);
 assert.equal(calls.at(-1).env.CITIZENAPP_SOURCE_ROOT,realpathSync(fileURLToPath(new URL('../../',import.meta.url))));
 assert.ok(calls.at(-1).env.CITIZENSDK_TEST_WORK_DIR.startsWith(join(work,'sdk-test-state-')));
 assert.ok(statSync(calls.at(-1).env.CITIZENSDK_TEST_WORK_DIR).isDirectory());
 if(process.platform==='darwin')assert.equal(readFileSync(calls.at(-1).env.MLS_TEST_LIBRARY,'utf8'),'MLS夹具');
 assert.equal(environment.CITIZENSDK_TEST_WORK_DIR,undefined);
 assert.equal(environment.DYLD_INSERT_LIBRARIES,undefined);
});

for(const options of [null,'','include: package:lints/recommended.yaml\n'])test('缺失或错误分析配置在任何工具运行前拒绝：'+String(options),async t=>{
 const work=fixture(t),project=join(work,'project');mkdirSync(project);if(options!==null)writeFileSync(join(project,'analysis_options.yaml'),options);
 let sent=false;await assert.rejects(hostTests({work},async()=>{sent=true;},{FLUTTER_ROOT:join(work,'flutter')}),/缺少启用官方flutter_lints的analysis_options/);assert.equal(sent,false);
});

test('宿主测试在启动 Flutter 前拒绝正式源码根',async t=>{
 const work=fixture(t),source=fileURLToPath(new URL('../../',import.meta.url));
 await assert.rejects(hostTests({work},async()=>assert.fail('不能在正式源码运行工具'),{
  FLUTTER_ROOT:join(work,'flutter'),CITIZENAPP_TEST_ROOT:source,
 }),/宿主测试只能写本轮普通工程/);
});

// 编译入口必须先生成并验收付款脚本，任一步失败都不能交付旧资源。 / The compilation entrance must be completed and the payment script must be accepted. If any step fails, the old resources cannot be delivered.
import {prepareTopup,verifyTopupArtifact} from '../../scripts/build.mjs';
import {execFileSync} from 'node:child_process';
function topupProject(t){
 const f=walletFixture(t),project=join(f.assets,'project'),sdk=join(project,'topup/web/node_modules/@metamask/connect-multichain');
 mkdirSync(join(sdk,'dist/browser/es'),{recursive:true});writeFileSync(join(sdk,'package.json'),JSON.stringify({version:'1.2.0'}));
 writeFileSync(join(sdk,'dist/browser/es/connect-multichain.mjs'),f.source);
 writeFileSync(join(project,'topup/web/metamask.js'),'stale');return project;
}
test('编译付款资源先原锁装配、补丁和生成，再运行最终脚本回归',async t=>{
 const project=topupProject(t),calls=[];
 await prepareTopup(project,{environment:{ESBUILD_BIN:'/declared/esbuild'},execute:async(command,args,cwd,sensitive,env)=>{
  calls.push(command);
  if(command==='/declared/esbuild'){
   assert.match(readFileSync(join(project,'topup/web/node_modules/@metamask/connect-multichain/dist/browser/es/connect-multichain.mjs'),'utf8'),/request\.params\?\.request\?\.method/);
   writeFileSync(join(project,'topup/web/metamask.js'),'current');
  }
  if(command===process.execPath){assert.equal(readFileSync(join(project,'topup/web/metamask.js'),'utf8'),'current');assert.equal(env.CITIZENAPP_TEST_ROOT,project);assert.deepEqual(args,['--test',join(project,'topup/test/bridge.test.mjs')]);}
 }});
 assert.deepEqual(calls,['npm','/declared/esbuild',process.execPath]);
});
test('装配、脚本生成或桥接回归失败均中断，不接受旧bundle',async t=>{
 for(const failAt of ['npm','/declared/esbuild',process.execPath]){
  const project=topupProject(t),calls=[];
  await assert.rejects(prepareTopup(project,{environment:{ESBUILD_BIN:'/declared/esbuild'},execute:async(command)=>{calls.push(command);if(command===failAt)throw Error('synthetic-step-failed');}}),/synthetic-step-failed/);
  assert.equal(calls.at(-1),failAt);
 }
});
test('iOS最终app与Android真实APK只接受本轮已验收脚本，拒绝旧资源及空资源',t=>{
 const project=topupProject(t),expected=join(project,'topup/web/metamask.js');writeFileSync(expected,'current');
 const app=join(project,'Runner.app'),ios=join(app,'Frameworks/App.framework/flutter_assets/packages/citizen_topup/web/metamask.js');mkdirSync(dirname(ios),{recursive:true});writeFileSync(ios,'current');
 verifyTopupArtifact(project,app,'ios');writeFileSync(ios,'stale');assert.throws(()=>verifyTopupArtifact(project,app,'ios'),/不一致/);
 const archiveRoot=join(project,'apk'),path='assets/flutter_assets/packages/citizen_topup/web/metamask.js',resource=join(archiveRoot,path),apk=join(project,'app.apk');mkdirSync(dirname(resource),{recursive:true});writeFileSync(resource,'current');
 execFileSync('/usr/bin/zip',['-q',apk,path],{cwd:archiveRoot});verifyTopupArtifact(project,apk,'android');
 writeFileSync(resource,'stale');rmSync(apk);execFileSync('/usr/bin/zip',['-q',apk,path],{cwd:archiveRoot});assert.throws(()=>verifyTopupArtifact(project,apk,'android'),/不一致/);
 writeFileSync(expected,'');assert.throws(()=>verifyTopupArtifact(project,apk,'android'),/不一致/);
});

// 本地与自动化原生资源使用同一个产品主题入口，缺失或带透明主色均拒绝。 / Native resource recipes share the product theme and reject missing or translucent colours.
test('App原生主题色来自唯一Flutter声明且错误声明不能回退',t=>{
 assert.equal(appThemeColor(),'#019473');
 const source=fixture(t);mkdirSync(join(source,'system/lib'),{recursive:true});
 for(const declaration of ['static const Color primary = Color(0xFF019473);','static const Color primary = Color(0xffabcdef);']){
  writeFileSync(join(source,'system/lib/theme.dart'),declaration);
  assert.equal(appThemeColor(source),declaration.includes('abcdef')?'#ABCDEF':'#019473');
 }
 for(const declaration of ['','static const Color primary = Color(0x80019473);']){
  writeFileSync(join(source,'system/lib/theme.dart'),declaration);assert.throws(()=>appThemeColor(source),/唯一不透明主色/);
 }
});
