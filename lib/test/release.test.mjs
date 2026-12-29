// 验证App源码和白皮书装配、平台构建声明及正式产物边界。 / Verify the App source code and white paper assembly, platform build declaration and release artifacts boundaries.

import {test} from 'node:test';
import {createHash} from 'node:crypto';
import assert from 'node:assert/strict';
import {execFileSync, spawn, spawnSync} from 'node:child_process';
import {chmodSync, copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, realpathSync, readdirSync, rmSync, symlinkSync, writeFileSync} from 'node:fs';
import {dirname, join} from 'node:path';
import {fileURLToPath,pathToFileURL} from 'node:url';
import {assembleProject,selectSDKRelease,resolveSDK,prepareFlutter,prepareGradle,build,buildMls,prepareWhitepaper,prepareIsar,prepareTestInputs,prepareSDK} from './run.mjs';
import {describeAction,testSuites} from '../../scripts/config.mjs';
import * as productConfig from '../../scripts/config.mjs';
import {prepareBundledResources,prepareNativeProject,releaseDownloadArgs,stageAppSource} from './run.mjs';
import {compileOptions, flutterBuildArguments} from '../../scripts/build.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
mkdirSync(join(root,'target/test'),{recursive:true});
const pubspec = readFileSync(join(root, 'pubspec.yaml'), 'utf8');
const pubLock = readFileSync(join(root, 'pubspec.lock'), 'utf8');
const podLock = readFileSync(join(root, 'ios/Podfile.lock'), 'utf8');

function whitepaperFixture(t){
 const work=mkdtempSync(join(root,'target/test/whitepaper-'));
 t.after(()=>rmSync(work,{recursive:true,force:true}));
 const source=join(work,'chain'),project=join(work,'project');
 mkdirSync(join(source,'assets','icons'),{recursive:true});
 const names=['whitepaper-node-diagram.svg','whitepaper-reserve-architecture.svg'];
 const markdown='# 合成白皮书\n'+names.map(name=>`<img src="./assets/icons/${name}">`).join('\n');
 writeFileSync(join(source,'CitizenChainWhitepaper.md'),markdown);
 for(const [index,name]of names.entries())writeFileSync(join(source,'assets','icons',name),`<svg xmlns="http://www.w3.org/2000/svg"><text>${index}</text></svg>`);
 return {work,source,project,names,markdown};
}

test('离线白皮书装配同源正文和两张原图，不回写真源或依赖官网',async t=>{
 const value=whitepaperFixture(t);
 const output=await prepareWhitepaper(value.project,{environment:{CITIZENCHAIN_WHITEPAPER_ROOT:value.source},execute:()=>{throw Error('不应联网');}});
 const text=readFileSync(output,'utf8');
 assert.ok(text.startsWith('# 合成白皮书\n'));
 assert.equal(readFileSync(join(value.source,'CitizenChainWhitepaper.md'),'utf8'),value.markdown);
 const images=[...text.matchAll(/data:image\/svg\+xml;base64,([^"\s]+)/gu)];
 assert.equal(images.length,2);
 for(const [index,name]of value.names.entries())assert.deepEqual(Buffer.from(images[index][1],'base64'),readFileSync(join(value.source,'assets','icons',name)));
 assert.ok(!text.includes('./assets/icons/'));assert.ok(!text.includes('https://'));
});

for(const missing of ['CitizenChainWhitepaper.md','assets/icons/whitepaper-node-diagram.svg','assets/icons/whitepaper-reserve-architecture.svg'])test('白皮书真实缺件必须失败：'+missing,async t=>{
 const value=whitepaperFixture(t);rmSync(join(value.source,missing));
 await assert.rejects(prepareWhitepaper(value.project,{environment:{CITIZENCHAIN_WHITEPAPER_ROOT:value.source},execute:()=>{throw Error('不允许替代来源');}}),/ENOENT/u);
 assert.equal(existsSync(join(value.project,'assets/documents/whitepaper.md')),false);
});

test('白皮书正文为空时失败，不生成空阅读资源',async t=>{
 const value=whitepaperFixture(t);writeFileSync(join(value.source,'CitizenChainWhitepaper.md'),' \n');
 await assert.rejects(prepareWhitepaper(value.project,{environment:{CITIZENCHAIN_WHITEPAPER_ROOT:value.source}}),/正文为空/u);
});

test('没有同级链仓时只在本轮现场检出main的正文和原图',async t=>{
 const value=whitepaperFixture(t),calls=[];
 const execute=async(command,args)=>{
  calls.push([command,...args]);
  if(args[0]==='clone'){
   const destination=args.at(-1);mkdirSync(join(destination,'assets','icons'),{recursive:true});
   copyFileSync(join(value.source,'CitizenChainWhitepaper.md'),join(destination,'CitizenChainWhitepaper.md'));
   for(const name of value.names)copyFileSync(join(value.source,'assets','icons',name),join(destination,'assets','icons',name));
  }
 };
 const output=await prepareWhitepaper(value.project,{sourceRoot:join(value.work,'app'),work:value.work,environment:{},execute});
 assert.ok(existsSync(output));assert.equal(calls.length,2);
 assert.ok(calls[0].includes('--branch=main'));
 assert.ok(calls[0].includes('https://github.com/crcfrcn/citizenchain.git'));
 assert.deepEqual(calls[1].slice(3),['sparse-checkout','set','--no-cone','/CitizenChainWhitepaper.md','/assets/icons/whitepaper-node-diagram.svg','/assets/icons/whitepaper-reserve-architecture.svg']);
});

test('发布Runner能加载装配模块并返回实际输入错误',()=>{
    const result=spawnSync(process.execPath,['--input-type=module','-e',
        'import {assembleProject} from "./lib/test/run.mjs";await assembleProject(process.env);'],
        {cwd:root,encoding:'utf8',env:{}});
    assert.equal(result.status,1,result.stderr);
    assert.match(result.stderr,/path.*argument.*undefined/u);
});

test('工程装配读取本次已检出提交，排除本机生成物和另一平台源码',t=>{
    const value=fixture(t), source=value.directory;
    const git=(...args)=>execFileSync('git',args,{cwd:source,env:{...process.env,
        GIT_AUTHOR_NAME:'Fixture',GIT_AUTHOR_EMAIL:'fixture@example.test',
        GIT_COMMITTER_NAME:'Fixture',GIT_COMMITTER_EMAIL:'fixture@example.test'},stdio:'ignore'});
    rmSync(join(source,'.git'),{recursive:true,force:true});git('init','-q');
    copyFileSync(join(root,'.gitignore'),join(source,'.gitignore'));
    const put=(path,content)=>{const file=join(source,path);mkdirSync(dirname(file),{recursive:true});writeFileSync(file,content);};
    put('pubspec.yaml','name: fixture');
    put('android/main.kt','已提交的输入');
    put('ios/space name.swift','文件名含空格');
    git('add','--','.gitignore','pubspec.yaml','android/main.kt','ios/space name.swift');
    git('commit','-qm','本轮提交');
    put('android/main.kt','未提交的工作树修改');
    put('ios/permission.swift','未提交平台源码');
    const generated=['ios/Runner/GeneratedPluginRegistrant.m','ios/Flutter/Generated.xcconfig',
        'user/.dart_tool/pub/workspace_ref.json','topup/web/node_modules/generated.js'];
    for(const path of generated)put(path,'本机生成物');
    for(const platform of ['android','ios']){
        const project=join(value.env.WORK,platform);mkdirSync(project);
        stageAppSource(source,project,platform);
        if(platform==='android'){
            assert.equal(readFileSync(join(project,'android/main.kt'),'utf8'),'已提交的输入');
            assert.equal(existsSync(join(project,'ios')),false);
        }else{
            assert.equal(readFileSync(join(project,'ios/space name.swift'),'utf8'),'文件名含空格');
            assert.equal(existsSync(join(project,'android')),false);
        }
        assert.equal(existsSync(join(project,'ios/permission.swift')),false);
        for(const path of generated)assert.equal(existsSync(join(project,path)),false,path);
    }
});

function compileFixtureArgs(platform){
    return ['--input-type=module','-e',`import {build} from ${JSON.stringify(pathToFileURL(join(root,'lib/test/run.mjs')).href)};await build(${JSON.stringify(platform)});`];
}

// 合成工具只记录编译调用和生成占位字节，不下载、不调用Flutter或真实签名。 / The synthesis tool only records compilation calls and generates placeholding bytes, and does not download, call Flutter or real signatures.
function fixture(t, platform = 'android', {localSdk = false} = {}) {
    const base = join(root, 'target/test');
    mkdirSync(base, {recursive: true});
    const container = mkdtempSync(join(base, 'compile-'));
    const directory = localSdk ? join(container, 'citizenapp') : container;
    t.after(() => rmSync(container, {recursive: true, force: true}));
    for (const path of ['scripts', '.git', 'lib/test', '.github', 'bin', 'target/build/21-1/project']) {
        mkdirSync(join(directory, path), {recursive: true});
    }
    copyFileSync(join(root, 'scripts/build.mjs'), join(directory, 'scripts/build.mjs'));
    copyFileSync(join(root, 'scripts/config.mjs'), join(directory, 'scripts/config.mjs'));
    copyFileSync(join(root,'lib/test/run.mjs'),join(directory,'lib/test/run.mjs'));
    const executable = (name, code) => {
        const path = join(directory, 'bin', name);
        writeFileSync(path, '#!' + process.execPath + '\n' + code);
        chmodSync(path, 0o700);
    };
    executable('git', 'console.log(process.argv.includes("show")?"version: 1.0.0":"a".repeat(40));');
    executable('flutter', `
        const fs = require('node:fs'), path = require('node:path');
        fs.appendFileSync(process.env.CALLS, JSON.stringify(process.argv.slice(2)) + '\\n');
        if (process.env.HOLD) setInterval(() => {}, 1000);
        else {
            const format = process.argv[3];
            const file = format === 'apk' ? 'build/app/outputs/flutter-apk/app-release.apk' :
                format === 'appbundle' ? 'build/app/outputs/bundle/release/app-release.aab' :
                format === 'ios' ? 'build/ios/iphoneos/Runner.app/Info.plist' :
                'build/ios/ipa/citizenapp.ipa';
            fs.mkdirSync(path.dirname(file), {recursive: true});
            fs.writeFileSync(file, 'fixture-' + format);
        }
    `);
    const android = join(directory, 'android');
    const analyzer = join(android, 'cmdline-tools/latest/bin/apkanalyzer');
    mkdirSync(dirname(analyzer), {recursive: true});
    writeFileSync(analyzer, '#!' + process.execPath + '\n' + `
        const fs=require('node:fs');
        const args=process.argv.slice(2);
        if(args.slice(0,4).join(' ')!=='dex code --class kotlin.Unit'||fs.readFileSync(args[4],'utf8')!=='fixture-apk')process.exit(19);
        fs.appendFileSync(process.env.DEX_CALLS,JSON.stringify(args)+'\\n');
        if(process.env.DEX_MODE==='error')process.exit(17);
        if(process.env.DEX_MODE==='missing-class')console.log('const-string \"kotlin.Unit\" INSTANCE');
        else {
            console.log('.class public final Lkotlin/Unit;');
            if(process.env.DEX_MODE!=='missing-field')console.log('.field public static final INSTANCE:Lkotlin/Unit;');
        }
    `, {mode: 0o700});
    const env = {
        ...process.env, PATH: join(directory, 'bin') + ':' + process.env.PATH,
        GITHUB_ACTIONS: 'true', GITHUB_REPOSITORY: 'crcfrcn/citizenapp',
        GITHUB_REF: 'refs/heads/main', GITHUB_EVENT_NAME: 'workflow_dispatch', PLATFORM: platform,
        GITHUB_WORKFLOW_REF: 'crcfrcn/citizenapp/.github/workflows/' + platform + '.yml@refs/heads/main',
        GITHUB_RUN_ID: '21', GITHUB_RUN_ATTEMPT: '1', GITHUB_RUN_NUMBER: '9',
        GITHUB_SHA: 'a'.repeat(40), CITIZENAPP_VERSION: '1.2.3',
        WORK: join(directory, 'target/build/21-1'),
        ANDROID_HOME: android, DEX_CALLS: join(directory, 'dex-calls.json'),
        FLUTTER_ROOT: directory, CALLS: join(directory, 'calls.jsonl'),
        GH_TOKEN: '', GITHUB_TOKEN: ''
    };
    return {directory, env, script: join(directory, 'scripts/build.mjs')};
}

test('编译入口直接调用Flutter并保留工具实际失败', t => {
    const value = fixture(t);
    writeFileSync(join(value.directory, 'bin/flutter'), '#!' + process.execPath + '\nconsole.error("Flutter合成错误");process.exit(17);\n');
    const result = spawnSync(process.execPath, compileFixtureArgs('android'), {
        env:{...value.env,GITHUB_REPOSITORY:'other/product'},encoding:'utf8',
    });
    assert.notEqual(result.status,0);
    assert.match(result.stderr,/Flutter合成错误/);
    assert.doesNotMatch(result.stderr,/只能在本平台|自动化源码提交不一致/);
});

for (const platform of ['android', 'ios']) {
    test(platform + '只通过Flutter官方Release命令生成准确本轮文件', t => {
        const value = fixture(t, platform);
        const result = spawnSync(process.execPath, compileFixtureArgs(platform), {env: value.env, encoding: 'utf8'});
        assert.equal(result.status, 0, result.stderr);
        const calls = readFileSync(value.env.CALLS, 'utf8').trim().split('\n').map(JSON.parse);
        assert.deepEqual(calls.map(args => args.slice(0, 2)), platform === 'android' ?
            [['build', 'apk'], ['build', 'appbundle']] : [['build', 'ipa']]);
        for (const args of calls) {
            assert.ok(args.includes('--release'));
            assert.equal(args[args.indexOf('--build-name') + 1], '1.2.3');
            assert.equal(args[args.indexOf('--build-number') + 1], '9');
            assert.equal(args.includes('--no-pub'), false);
        }
        const title = '公民·' + (platform === 'ios' ? 'iOS' : 'Android') + '·v1.2.3';
        const output = join(value.directory, 'target/build/21-1/artifact', title);
        for (const suffix of platform === 'ios' ? ['ipa'] : ['apk', 'aab']) {
            assert.ok(existsSync(output + '.' + suffix));
        }
        assert.equal(existsSync(join(value.directory, 'target/build/21-1/build-active.json')), false);
        assert.equal(existsSync(value.env.DEX_CALLS),platform==='android');
        if(platform==='android')assert.equal(readFileSync(value.env.DEX_CALLS,'utf8').trim().split('\n').length,1);
    });
}

test('准确任务现场被占用时拒绝第二次编译', t => {
    const value = fixture(t);
    const marker = join(value.directory, 'target/build/21-1/build-active.json');
    writeFileSync(marker, '{"pid":42,"groups":[]}');
    const result = spawnSync(process.execPath, compileFixtureArgs('android'), {env: value.env, encoding: 'utf8'});
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /占用/);
    assert.equal(readFileSync(marker, 'utf8'), '{"pid":42,"groups":[]}');
    assert.equal(existsSync(value.env.CALLS), false);
});

for (const platform of ['android', 'ios']) test(platform+'本机编译由Flutter读取pubspec版本且不接受云端版号覆盖', async t => {
    const value=fixture(t);
    writeFileSync(join(value.env.WORK,'project/pubspec.yaml'),'name: fixture\nversion: 2.3.4+56\n');
    const artifact=await build(platform,{local:true,work:value.env.WORK,environment:value.env});
    assert.equal(artifact,join(value.env.WORK,platform==='android'?
        'project/build/app/outputs/flutter-apk/app-release.apk':'project/build/ios/iphoneos/Runner.app'));
    assert.ok(existsSync(artifact));
    assert.equal(existsSync(join(value.env.WORK,'artifact')),false);
    const calls=readFileSync(value.env.CALLS,'utf8').trim().split('\n').map(JSON.parse);
    assert.equal(calls.length,1);
    assert.deepEqual(calls[0].slice(0,2),['build',platform==='android'?'apk':'ios']);
    assert.equal(calls[0].includes('--build-name'),false);
    assert.equal(calls[0].includes('--build-number'),false);
    assert.ok(calls[0].includes('--release'));
    assert.equal(calls[0].includes('--no-codesign'),platform==='ios');
    assert.equal(calls[0].includes('--no-pub'),false);
    assert.match(readFileSync(join(value.env.WORK,'project/pubspec.yaml'),'utf8'),/version: 2\.3\.4\+56/);
    assert.equal(value.env.GITHUB_RUN_NUMBER,'9');
});

test('双端仅为本机显式诊断编译启用同一个 Flutter 开关', () => {
    const flag = '--dart-define=CITIZENAPP_DIAGNOSTICS=true';
    for (const platform of ['ios', 'android']) {
        const request = ['compile', platform];
        const normal = flutterBuildArguments(compileOptions(request, {}), {});
        assert.ok(normal.includes('--release'));
        assert.ok(!normal.includes(flag));
        assert.deepEqual(
            flutterBuildArguments(compileOptions([...request, '--diagnostics'], {}), {}),
            [...normal, flag],
        );
        assert.throws(() => compileOptions([...request, '--diagnostics'], {GITHUB_ACTIONS: 'true'}), /塔塔自动化/);
        assert.throws(() => compileOptions([...request, '--diagnostics', '--diagnostics'], {}), /用法/);
        assert.deepEqual(flutterBuildArguments(compileOptions(request, {}), {}), normal);
    }
});

for (const platform of ['android','ios']) test(platform+'安装器根据本机工作区源码调用SDK原生构建步骤',async t=>{
 const source=readFileSync(join(root,'scripts/build.mjs'),'utf8');
 assert.match(source,/await prepareSDK\(\{root,work:project,environment:\{\.\.\.env,PLATFORM:platform\}\}\)/u);
 assert.doesNotMatch(source,/sdkRoot|citizensdk\/scripts\/build[.]mjs|pubspec_overrides/u);
 const {directory}=fixture(t);
 const sdk=join(directory,'citizensdk'),app=join(directory,'citizenapp'),work=join(directory,'work');
 const sdkDirectory=platform==='ios'?'apple':platform;
 const tools=join(directory,'tools'),zxing=join(tools,'sources/zxing-cpp-3.1.1/core/src');
 mkdirSync(zxing,{recursive:true});mkdirSync(join(sdk,'core'),{recursive:true});
 writeFileSync(join(zxing,'ZXingC.h'),'locked source fixture');
 writeFileSync(join(sdk,'core/Cargo.toml'),'[package]\nversion = "2.4.5"\n');
 const calls=[],ref='1'.repeat(40),native='set -e\nprintf native';
 const execute=(command,args,{cwd,env})=>{
  calls.push(command);assert.equal(cwd,sdk);
  assert.equal(env.GH_TOKEN,undefined);assert.equal(env.GITHUB_TOKEN,undefined);
  if(command==='git')switch(args.join(' ')){
   case 'rev-parse --show-toplevel':return sdk;
   case 'branch --show-current':return 'main';
   case 'remote get-url origin':return 'https://github.com/crcfrcn/citizensdk.git';
   case 'rev-parse HEAD':return ref;
   case 'status --porcelain':return ' M '+sdkDirectory+'/'+(platform==='ios'?'ios.swift':'Sdk.kt');
  }
  if(command==='/usr/bin/ruby'){
   assert.equal(args.at(-1),join(sdk,'.github/workflows',platform+'.yml'));
   return JSON.stringify({directory:sdkDirectory,recipe:native});
  }
  assert.equal(command,'/bin/bash');assert.deepEqual(args,['-c',native]);
  assert.equal(env.SDK_DIR,sdkDirectory);assert.equal(env.SDK_VERSION,'2.4.5');
  assert.equal(env.RUSTUP_AUTO_INSTALL,'0');assert.equal(env.SDK_ZXING_ROOT,dirname(dirname(zxing)));
  writeFileSync(join(env.SDK_BUILD,'out','fixture'),'native SDK');
 };
 const env={PLATFORM:platform,FLUTTER_ROOT:join(tools,'flutter'),GH_TOKEN:'fixture',GITHUB_TOKEN:'fixture'};
 const result=await prepareSDK({root:app,work,environment:env,execute});
 assert.equal(readFileSync(join(result.output,'fixture'),'utf8'),'native SDK');
 assert.deepEqual(JSON.parse(readFileSync(join(work,'sdk-sources.json'),'utf8')).citizensdk,
  {source:'local_workspace',software_version:'2.4.5',git_commit_sha:ref,working_tree_dirty:true});
 assert.deepEqual(calls,['git','git','git','git','git','/usr/bin/ruby','/bin/bash']);
 await assert.rejects(prepareSDK({root:join(directory,'elsewhere','app'),work,environment:env,
  execute:()=>assert.fail('本机缺少源码时不得执行远端选版或构建')}),/本机SDK需要/);
});

for (const phase of ['app']) {
    test(phase + '取消等待真实合成工具退出后才释放本轮编译标记', {timeout: 15000}, async t => {
        const value = fixture(t);
        const child = spawn(process.execPath, compileFixtureArgs('android'), {
            env: {...value.env, HOLD: '1'}, stdio: ['ignore', 'ignore', 'pipe']
        });
        t.after(() => { try { child.kill('SIGKILL'); } catch {} });
        const finished = new Promise(resolve => child.once('close', code => resolve(code)));
        for (let attempt = 0; attempt < 100 && !existsSync(value.env.CALLS); attempt++) {
            await new Promise(resolve => setTimeout(resolve, 30));
        }
        assert.ok(existsSync(value.env.CALLS));
        child.kill('SIGTERM');
        assert.notEqual(await finished, 0);
        assert.equal(existsSync(join(value.directory, 'target/build/21-1/build-active.json')), false);
    });
}

test('自动化没有手动依赖阶段或输入，失效命令不会启动编译', t => {
    const value = fixture(t);
    const result = spawnSync(process.execPath, [value.script, 'workflow', 'dependencies', 'android'], {env: value.env, encoding: 'utf8'});
    assert.equal(result.status, 1, result.stderr);
    assert.match(result.stderr,/用法：node scripts\/build\.mjs compile android\|ios/u);
    assert.equal(existsSync(value.env.CALLS), false);
    assert.equal(existsSync(join(value.directory, 'target/build/21-1/build-active.json')), false);
});

function runnerStep(platform,name){
    const workflow=readFileSync(join(root,'.github/workflows',platform+'.yml'),'utf8');
    const start=workflow.indexOf('      - name: '+name+'\n');
    assert.ok(start>=0,name);
    const next=/^ {2}\S|^ {6}- /mu.exec(workflow.slice(start+1));
    const block=workflow.slice(start,next?start+1+next.index:workflow.length).split('        run: |\n')[1];
    assert.ok(block,name);
    return block.replace(/^ {10}/gmu,'');
}
test('双端在装配前准备锁定的Runner工具', () => {
    for (const platform of ['ios','android']) {
        const workflow=readFileSync(join(root,'.github/workflows',platform+'.yml'),'utf8');
        assert.ok(workflow.indexOf('准备官方工具和本轮目录')<workflow.indexOf('按本产品原锁装配普通工程'));
        const prepare=runnerStep(platform,'准备官方工具和本轮目录');
        assert.match(prepare,/await prepareFlutter\(process\.env\.PLATFORM,process\.env/u);
        const tools=readFileSync(join(root,'lib/test/run.mjs'),'utf8');
        assert.match(tools,/flutterSource = 'https:\/\/github\.com\/flutter\/flutter\.git'/u);
        assert.match(tools,/flutterVersion = '3\.47\.2'/u);
        assert.match(tools,/flutterRevision = 'd3b14c876900e553bc736ca19295fc09e3853e8e'/u);
        assert.match(tools,/pinned = async tool => .*'rev-parse','HEAD'/u);
    }
});

const releaseScript = join(root,'scripts/build.mjs');
for(const platform of ['ios','android']) test(platform+'Runner准备原版本工具并保护占用现场',t=>{
    const {directory,env}=fixture(t,platform), sdk=join(directory,'Library/Android/sdk');
    const sdkmanager=join(sdk,'cmdline-tools/latest/bin/sdkmanager'), calls=join(directory,'prepare.jsonl');
    const code='process.getBuiltinModule("node:fs").appendFileSync(process.env.PREPARE_CALLS,JSON.stringify(process.argv.slice(1))+"\\n");';
    mkdirSync(dirname(sdkmanager),{recursive:true});
    for(const path of [sdkmanager,...['gem','npm','rustup'].map(name=>join(directory,'bin',name))])
        writeFileSync(path,'#!'+process.execPath+'\n'+code,{mode:0o700});
    const flutter=join(directory,'bin/flutter');
    writeFileSync(flutter,'#!'+process.execPath+'\n'+code,{mode:0o700});
    mkdirSync(join(directory,'bin/cache'),{recursive:true});
    writeFileSync(join(directory,'bin/git'),'#!/bin/sh\nprintf "%s\\n" d3b14c876900e553bc736ca19295fc09e3853e8e\n',{mode:0o700});
    mkdirSync(join(directory,'topup/web'),{recursive:true});
    copyFileSync(join(root,'topup/web/package.json'),join(directory,'topup/web/package.json'));
    const input={...env,HOME:directory,GITHUB_WORKSPACE:directory,GITHUB_ENV:join(directory,'env'),
        GITHUB_PATH:join(directory,'path'),PREPARE_CALLS:calls};
    const invoke=(name,work=env.WORK)=>spawnSync('/bin/bash',['-c',runnerStep(platform,name)],
        {cwd:directory,env:{...input,WORK:work},encoding:'utf8'});
    const prepared=invoke('准备官方工具和本轮目录');
    assert.equal(prepared.status,0,prepared.stderr);
    const commands=readFileSync(calls,'utf8').trim().split('\n').map(JSON.parse);
    const precache=commands.find(args=>args.includes('precache'));
    assert.ok(precache);
    assert.equal(realpathSync(precache[0]),realpathSync(flutter));
    assert.deepEqual(precache.slice(1),['--no-version-check','precache','--'+platform]);
    assert.ok(commands.some(args=>args.includes('esbuild@0.28.1')));
    const sdkArgs=commands.find(([file])=>file===sdkmanager);
    assert.ok(sdkArgs.includes('cmake;3.31.6'));
    assert.equal(sdkArgs.includes('ndk;28.2.13676358'),platform==='android');
    assert.equal(commands.some(args=>args.includes('cocoapods')),platform==='ios');
    const marker=join(env.WORK,'build-active.json');
    writeFileSync(marker,'{}');
    const occupied=invoke('清理本轮普通现场和签名输入');
    assert.notEqual(occupied.status,0);
    assert.match(occupied.stderr,/保留现场/);
    assert.notEqual(invoke('清理本轮普通现场和签名输入',directory).status,0);
    assert.ok(existsSync(marker));
    rmSync(marker);
    const cleaned=invoke('清理本轮普通现场和签名输入');
    assert.equal(cleaned.status,0,cleaned.stderr);
    assert.ok(!existsSync(env.WORK));
});

function versionProgram(platform){
    const workflow=readFileSync(join(root,'.github/workflows',platform+'.yml'),'utf8');
    const block=/node --input-type=module >> "\$GITHUB_OUTPUT" <<'NODE'\n([\s\S]*?)          NODE/u.exec(workflow);
    assert.ok(block);
    return block[1];
}

function versionFor(platform,{releases=[],read=()=>releases,initial='1.0.0'}={}) {
    const calls=[];
    const program=versionProgram(platform);
    const start=program.indexOf('async function readVersion(');
    const end=program.indexOf("console.log('version='",start);
    assert.ok(start>=0&&end>start);
    const readVersion=Function('return ('+program.slice(start,end).trim()+')')();
    return {calls,run:async()=>{
        const version=await readVersion(platform,{},{
            read:path=>{
                calls.push(path);
                return read(path);
            },
            readInitial:()=> 'version: '+initial+'\n'
        });
        return 'version='+version;
    }};
}
for (const platform of ['ios', 'android']) {
    const label = platform === 'ios' ? 'iOS' : 'Android';
    const release = (version,id,date,extra={}) => ({id,tag_name:'公民·'+label+'·v'+version,
      draft:false,prerelease:false,published_at:date,...extra});
    test(platform + '塔塔自动化只读取上一条正式Tag并递增版本', async () => {
        const workflow=readFileSync(join(root,'.github/workflows/'+platform+'.yml'),'utf8');
        assert.match(workflow,/console\.log\('version='\+await readVersion\(process\.env\.PLATFORM\)\)/u);
        const latest=release('1.0.99',10,'2026-02-01');
        const read=path=>path.endsWith('&page=1')?[release('1.0.100',11,'2026-03-01'),
            release('9.0.0',12,'2026-04-01',{draft:true}),...Array(98).fill({draft:true})]
            :path.endsWith('&page=2')?[release('1.0.98',9,'2026-01-01'),latest,
                release('8.0.0',13,'2026-05-01',{prerelease:true})]:assert.fail(path);
        const ci=versionFor(platform,{read});
        assert.equal(await ci.run(),'version=1.0.101');
        assert.deepEqual(ci.calls,['releases?per_page=100&page=1','releases?per_page=100&page=2']);
        const initial='1.2.3+9';
        assert.equal(await versionFor(platform,{initial}).run(),'version=1.2.3');
        const verify=options=>versionFor(platform,options).run;
        await assert.rejects(verify({releases:[release('1.0.01',10,'2026-01-01')]}),/正式版本记录无效/);
        await assert.rejects(verify({read:()=>({})}),/正式Release列表无效/);
        const failure=new Error('合成GitHub读取错误');
        await assert.rejects(verify({read:()=>{throw failure}}),error=>error===failure);
    });
    test(platform+'平台装配保留Flutter模板配置并使用同一张原生启动图',t=>{
        const f=fixture(t,platform),project=join(f.env.WORK,'project'),native=join(project,platform);
        const put=(path,text)=>{const file=join(native,path);mkdirSync(dirname(file),{recursive:true});writeFileSync(file,text);};
        const read=path=>readFileSync(join(native,path),'utf8');
        const entry='app/src/main/kotlin/com/crcfrcn/citizenapp/MainActivity.kt';
        const storyboard='Runner/Base.lproj/LaunchScreen.storyboard',icons='Runner/Assets.xcassets/AppIcon.appiconset',legacy='Runner/Assets.xcassets/LaunchImage.imageset';
        const storyboardTemplate='<document><viewControllerLayoutGuide type="bottom" id="safe-bottom"/><view key="view" id="view"><subviews><imageView contentMode="center" image="LaunchImage" id="logo"></imageView></subviews>'+
            '<constraints><constraint firstItem="logo" firstAttribute="centerX" secondItem="view"/>'+
            '<constraint firstItem="logo" firstAttribute="centerY" secondItem="view"/></constraints>'+
            '</view><resources><image name="LaunchImage" width="168" height="185"/></resources></document>';
        if(platform==='android'){
            put('settings.gradle.kts','id("com.android.application") version "8.0.0"\nid("org.jetbrains.kotlin.android") version "2.0.0"');
            put('gradle/wrapper/gradle-wrapper.properties','distributionUrl=https://services.gradle.org/distributions/gradle-8.0.0-all.zip');
            put(entry,'Flutter模板入口');put('app/src/main/res/values/styles.xml','Flutter官方主题');
        }else{
            put(storyboard,storyboardTemplate);
            put(icons+'/Contents.json',JSON.stringify({images:[{size:'20x20',scale:'2x',filename:'icon40.png'}]}));
            put(legacy+'/Contents.json','{}');put('Runner/Runner-Bridging-Header.h','#import "GeneratedPluginRegistrant.h"');
            const template=join(f.directory,'packages/flutter_tools/templates/cocoapods/Podfile-ios');
            mkdirSync(dirname(template),{recursive:true});writeFileSync(template,"# platform :ios, '15.0'\nflutter_install_all_ios_pods File.dirname(File.realpath(__FILE__))\npost_install do |installer|\nend\n");
        }
        prepareNativeProject(project,platform,{source:root,flutterRoot:f.directory});
        assert.equal(existsSync(join(project,platform==='ios'?'android':'ios')),false);
        if(platform==='android'){
            assert.equal(read('app/src/androidTest/assets/signing_outcome.json'),
                readFileSync(join(root,'system/test/signing_outcome.json'),'utf8'));
            assert.equal(existsSync(join(native,entry)),false);
            assert.deepEqual(read('app/MainActivity.kt'),readFileSync(join(root,'android/main.kt'),'utf8'));
            const mainActivity=read('app/AndroidManifest.xml').match(/<activity\b[^>]*android:name="\.MainActivity"[^>]*>[\s\S]*?<\/activity>/u)?.[0];
            assert.ok(mainActivity);
            assert.match(mainActivity,/android:screenOrientation="portrait"/u);
            assert.match(mainActivity,/<property\s+android:name="android\.window\.PROPERTY_COMPAT_ALLOW_RESTRICTED_RESIZABILITY"\s+android:value="true"\s*\/>/u);
            for(const path of ['../square','../tests'])assert.ok(read('app/build.gradle.kts').includes('"'+path+'"'));
            assert.match(read('settings.gradle.kts'),/com\.android\.application"\) version "9\.0\.1"/);
            assert.doesNotMatch(read('app/build.gradle.kts'),/id\("org\.jetbrains\.kotlin\.android"\)/);
            assert.match(read('gradle/wrapper/gradle-wrapper.properties'),/gradle-9\.1\.0-bin\.zip/);
            const res='app/src/main/res/';
            assert.match(read(res+'values/strings.xml'),/name="app_name">公民/);
            assert.match(read(res+'values-en/strings.xml'),/>CitizenApp</);
            assert.match(read(res+'xml/network_security_config.xml'),/cleartextTrafficPermitted="false"/);
            assert.equal(read(res+'values/styles.xml'),'Flutter官方主题');
            for(const directory of ['drawable','drawable-v21']){
                const launch=read(res+directory+'/launch_background.xml');
                assert.match(launch,/<item android:drawable="@android:color\/white"\/>/);
                assert.doesNotMatch(launch,/<bitmap\b|launch_artwork/);
            }
            for(const directory of ['values-v31','values-night-v31']){
                assert.match(read(res+directory+'/styles.xml'),/windowSplashScreenBackground">@android:color\/white/);
                assert.match(read(res+directory+'/styles.xml'),/windowSplashScreenAnimatedIcon">@drawable\/launch_clear_icon/);
            }
            assert.match(read(res+'drawable/launch_clear_icon.xml'),/fillColor="#00000000"/);
            assert.deepEqual(readFileSync(join(native,res,'drawable-nodpi','launch_artwork.png')),readFileSync(join(root,'assets/logo/launch480.png')));
        }else{
            const xcode=read('Runner.xcodeproj/project.pbxproj');
            assert.ok(xcode.includes('path = ../system/test/signing_outcome.json; sourceTree = SOURCE_ROOT;'));
            assert.match(xcode,/331C807F294A63A400263BE5 \/\* Resources \*\/ = \{[^}]*signing_outcome\.json in Resources/u);
            for(const [source,path] of [['app.swift','source/AppDelegate.swift'],['media.swift','square/SquareMediaChannel.swift'],
              ['chat.swift','chat/ChatMediaChannel.swift'],['tests.swift','tests/RunnerTests.swift'],['ui.swift','tests/RunnerUITests.swift']]){
                assert.ok(xcode.includes('path = '+path+'; sourceTree = SOURCE_ROOT;'));
                assert.equal(read(path),readFileSync(join(root,'ios',source),'utf8'));
            }
            assert.match(read('Runner/Runner.entitlements'),/\$\(APS_ENVIRONMENT\)/);
            assert.match(read('Podfile'),/flutter_install_all_ios_pods[\s\S]*isar_community_flutter_libs\/libisar\.a/);
            assert.equal(read('Runner/Runner-Bridging-Header.h'),'#import "GeneratedPluginRegistrant.h"');
            const artwork=readFileSync(join(root,'assets/logo/launch480.png'));
            const revision=createHash('sha256').update(storyboardTemplate).update(artwork).digest('hex').slice(0,12);
            const launchName='CitizenLaunchScreen'+revision;
            const launchLogo='CitizenLaunchArtwork'+revision+'.png';
            assert.match(read('Runner/Info.plist'),new RegExp('<key>UILaunchStoryboardName</key>\\s*<string>'+launchName+'</string>'));
            assert.doesNotMatch(read('Runner/Info.plist'),/<key>UILaunchScreen<\/key>/);
            assert.ok(xcode.includes('Base.lproj/'+launchName+'.storyboard'));
            assert.ok(xcode.includes(launchName+'.storyboard in Resources'));
            assert.ok(xcode.includes(launchLogo+' in Resources'));
            assert.doesNotMatch(xcode,/CitizenLaunchArtwork\.png/);
            assert.equal(existsSync(join(native,storyboard)),false);
            const text=read('Runner/Base.lproj/'+launchName+'.storyboard');
            assert.ok(text.includes('contentMode="scaleAspectFit" image="'+launchLogo+'"'));
            assert.ok(text.includes('<image name="'+launchLogo+'" width="780" height="1688"/>'));
            assert.doesNotMatch(text,/"LaunchImage"|<label\b|firstAttribute="center[XY]"/);
            for(const edge of ['top','bottom','leading','trailing']){
                assert.ok(text.includes('firstAttribute="'+edge+'" secondItem="view" secondAttribute="'+edge+'"'));
            }
            assert.deepEqual(readFileSync(join(native,'Runner',launchLogo)),artwork);
            assert.deepEqual(readFileSync(join(native,icons,'icon40.png')),readFileSync(join(root,'assets/logo/icon40.png')));
            assert.equal(existsSync(join(native,legacy)),false);
        }
    });
}

test('共用入口从真实包根URI定位Isar，保留转义路径和缺件行为',t=>{
    const {directory:work}=fixture(t), cache=join(work,'cache pub/isar_community_flutter_libs-3.3.2');
    const config=join(work,'project/.dart_tool/package_config.json'), output=join(work,'env');
    mkdirSync(dirname(config),{recursive:true});
    mkdirSync(join(cache,'macos'),{recursive:true});
    const source=join(cache,'macos/libisar.dylib');
    writeFileSync(source,'Isar测试输入');
    const environment={WORK:work,GITHUB_ENV:output};
    for(const uri of [pathToFileURL(cache).href,'../../cache%20pub/isar_community_flutter_libs-3.3.2']){
        for(const suffix of ['', '/']){
            writeFileSync(output,'');
            writeFileSync(config,JSON.stringify({packages:[{name:'isar_community_flutter_libs',rootUri:uri+suffix}]}));
            const input=prepareIsar(environment);
            assert.equal(readFileSync(join(work,'libisar.dylib'),'utf8'),'Isar测试输入');
            assert.equal(input,join(work,'libisar.dylib'));
            assert.equal(readFileSync(output,'utf8'),'');
        }
    }
    writeFileSync(output,'');
    rmSync(source);
    assert.throws(()=>prepareIsar(environment),/ENOENT/);
    writeFileSync(config,JSON.stringify({packages:[]}));
    assert.throws(()=>prepareIsar(environment),/原锁缺少Isar/);
    assert.equal(readFileSync(output,'utf8'),'');
});

test('CitizenSDK来源只取产品声明，Runner不沿用本机Git锁的SDK提交', () => {
    assert.equal(productConfig.sdkRepository,'crcfrcn/citizensdk');
    assert.doesNotMatch(pubspec,/^  citizen_sdk:/mu);
    const workflow=readFileSync(join(root,'lib/test/run.mjs'),'utf8');
    assert.ok(workflow.includes('mapSdkSource(project,name,sdk,{chain})'));
    assert.ok(workflow.includes('const repository=sdkRepository'));
    assert.ok(podLock.includes('PODS:'));
});

test('CitizenApp不重复声明SDK内部依赖或未使用的协议生成器', () => {
    assert.doesNotMatch(pubspec, /^  (?:cupertino_icons|protoc_plugin|build_runner|isar_community_generator|camera|record|just_audio|protobuf|fixnum|blurhash_dart):/mu);
    assert.match(pubspec, /dev_dependencies:[\s\S]*^  image: 4[.]9[.]1$/mu);
});

test('CitizenApp二维码非UI能力只由SDK提供', () => {
    for (const source of [pubspec, pubLock]) assert.doesNotMatch(source, /^  (?:qr|qr_flutter|mobile_scanner):/mu);
    assert.doesNotMatch(podLock, /mobile_scanner/u);
    const preview = readFileSync(join(root, 'system/lib/scan.dart'), 'utf8');
    const display = readFileSync(join(root, 'system/lib/qr.dart'), 'utf8');
    assert.match(preview, /qr[.]openQrCapture\(purpose\)/u);
    assert.match(preview, /Texture\(textureId: capture[.]textureId\)/u);
    assert.match(display, /_qr![.]encodeQr\(data, scale: 1\)/u);
    assert.match(display, /qr[.]qrEncoder\(widget[.]data\)/u);
    assert.match(display, /qr[.]qrProfile/u);
    assert.doesNotMatch(display, /(?:package:(?:qr|qr_flutter)|GMBQR1:|bytewords|fountain)/u);
    const caller = readFileSync(join(root, 'lib/navigation.dart'), 'utf8');
    assert.ok(caller.includes("import 'package:citizen_system/sdk.dart';"));
    assert.equal(caller.includes('package:citizen_sdk/src/'), false);
});

test('CitizenSDK自动化均使用正式Release及所属SDK消费入口', async () => {
    const builder = readFileSync(join(root, 'lib/test/run.mjs'), 'utf8');
    for (const platform of ['ios', 'android']) {
        const workflow = readFileSync(join(root, '.github/workflows', platform + '.yml'), 'utf8');
        assert.doesNotMatch(workflow, /sdk_run|CITIZENSDK_PACKAGE|CITIZENSDK_ATTEMPT/u);
        assert.ok(workflow.includes('await assembleProject(process.env)'));
    }
    assert.match(builder, /await prepareSDK\(\{root,work,environment:env,execute\}\)/u);
    assert.doesNotMatch(builder.slice(builder.indexOf('export async function resolveSDK'),builder.indexOf('export async function verifyAndroidRuntime')), /rev-parse|scripts\/automation[.]mjs/u);
    assert.doesNotMatch(builder, /请指定已成功|缺少本产品原锁的完整SDK交付目录/u);
    const action = await describeAction({flow:'release',platform:'android'});
    assert.deepEqual(action,{repository:'crcfrcn/citizenapp',workflow:'android.yml',ref:'main',inputs:{}});
    assert.doesNotMatch(builder,/requireAutomationBuild|sandbox-exec|CITIZENAPP_OFFLINE|缺少SDK声明的现有ZXing/);

});

const flutterRevision = 'd3b14c876900e553bc736ca19295fc09e3853e8e';
function flutterFiles(tool) {
    mkdirSync(join(tool,'.git'), {recursive:true});
    mkdirSync(join(tool,'bin/cache'), {recursive:true});
    writeFileSync(join(tool,'bin/flutter'),'fixture');
}

test('同版Flutter直接交官方precache复用对应平台缓存', async t => {
    const cache = join(fixture(t).directory, 'target/cache/flutter');
    flutterFiles(cache);
    const commands = [];
    const execute = async (file, args) => {
        if (args[0] === 'rev-parse') return flutterRevision;
        commands.push([file,args]);
    };
    const options = {cache, candidates:[cache], execute};
    for (const platform of ['android','ios']) {
        assert.equal(await prepareFlutter(platform, {}, options), cache);
    }
    assert.deepEqual(commands, [
        [join(cache,'bin/flutter'), ['--no-version-check','precache','--android']],
        [join(cache,'bin/flutter'), ['--no-version-check','precache','--ios']],
    ]);
});

test('同版Flutter已有缓存锁不阻塞官方工具，原锁和其它现场保持',async t=>{
 const cache=join(fixture(t).directory,'target/cache/flutter');flutterFiles(cache);
 mkdirSync(cache+'.lock');writeFileSync(join(cache+'.lock','owner'),'another-build');
 const calls=[];
 const result=await prepareFlutter('android',{}, {cache,candidates:[cache],execute:async(file,args)=>{
  if(args[0]==='rev-parse')return flutterRevision;
  calls.push([file,args]);
 }});
 assert.equal(result,cache);assert.equal(calls.length,1);
 assert.equal(readFileSync(join(cache+'.lock','owner'),'utf8'),'another-build');
});

test('Flutter完全缺失时才取官方锁定版本，准备失败保留原错误且不留下半成品', async t => {
    const cache = join(fixture(t).directory, 'target/cache/flutter');
    const commands = [];
    const failure = new Error('官方引擎准备失败');
    let fail = true;
    const execute = async (file,args) => {
        if (args[0] === 'rev-parse') return flutterRevision;
        commands.push(args);
        if (args[0] === 'clone') {
            assert.equal(file, '/usr/bin/git');
            assert.deepEqual(args.slice(0,-1), ['clone','--branch','3.47.2','--depth','1','https://github.com/flutter/flutter.git']);
            flutterFiles(args.at(-1));
            return;
        }
        assert.deepEqual(args, ['--no-version-check','precache','--ios']);
        if (fail) throw failure;
    };
    const options = {cache, candidates:[cache], execute};
    await assert.rejects(prepareFlutter('ios', {}, options), error => error === failure);
    assert.equal(existsSync(cache), false);
    assert.equal(existsSync(cache + '.lock'), false);
    fail = false;
    assert.equal(await prepareFlutter('ios', {}, options), cache);
    assert.deepEqual(commands.map(args => args[0]), ['clone','--no-version-check','clone','--no-version-check']);
    assert.equal(await prepareFlutter('ios', {}, options), cache);
    assert.equal(commands.length, 5);
});

test('SDK选版拒绝缺失或错误平台，不从旧Pub锁补值',async()=>{
 for(const platform of [undefined,'apple','windows','macos','']){
  await assert.rejects(resolveSDK({root:'/workspace/citizenapp',environment:{PLATFORM:platform},execute:()=>{throw Error('不得读取其他来源');}}),/明确Android或iOS平台/u);
 }
 assert.equal(productConfig.sdkRepository,'crcfrcn/citizensdk');
});

// 正式Release选择的测试回执只提供公开发布身份。
function sdkVersion(product, version, id, attempt = 1) {
    const proof = {product_id:product,platform:'android',software_version:version,
        git_commit_sha:id.toString(16).padStart(40,'0'),producer_run_id:id,producer_run_attempt:attempt};
    return {proof,
        release:{id,tag_name:'公民SDK·Android·v' + version,draft:false,prerelease:false,
            published_at:'2026-10-28',body:JSON.stringify(proof)},
        run:{id,status:'completed',conclusion:'success',head_sha:proof.git_commit_sha,run_attempt:attempt}
    };
}
test('CitizenSDK云端仅按声明自动选成功版本，来源在编译前固定', async () => {
    const selected=sdkVersion('citizensdk','2.0.7',70), calls=[];
    const execute=(command,args)=>{
        assert.equal(command,'gh');calls.push(args[1]);
        assert.ok(args[1].startsWith('repos/crcfrcn/citizensdk/'));
        return JSON.stringify(args[1].includes('/releases?')?[selected.release]:selected.run);
    };
    for(let round=0;round<2;round++){
        const result=await resolveSDK({root:'/workspace/citizenapp',pubspec,
            environment:{PLATFORM:'android',GITHUB_ACTIONS:'true',GITHUB_REPOSITORY:'crcfrcn/citizenapp'},execute});
        assert.deepEqual([result.name,result.ref,result.version],['citizensdk',selected.run.head_sha,'2.0.7']);
        const before=result.selected.release.id;
        selected.release={...selected.release,id:before+1};
        assert.equal(result.selected.release.id,before);
    }
    assert.equal(calls.length,2);
});

test('SDK正式附件按真实名称唯一匹配，空label不影响下载且只接受已上传件',()=>{
    const request={tag:'sdk-v2.0.7',repo:'crcfrcn/citizensdk',name:'citizensdk-android-2.0.7.zip',output:'/fixture/sdk.zip',uploaded:true};
    const asset={label:'',name:request.name,state:'uploaded'};
    const args=['release','download',request.tag,'--repo',request.repo,'--pattern',request.name,'--output',request.output];
    assert.deepEqual(releaseDownloadArgs({...request,assets:[asset]}),args);
    for(const assets of [[],[asset,asset],[{...asset,state:'new'}]])
        assert.throws(()=>releaseDownloadArgs({...request,assets}),/附件缺失或重复/);
    assert.deepEqual(releaseDownloadArgs({...request,uploaded:false,assets:[{name:asset.name}]}),args);
});

test('SDK附件下载失败立即停止，不解包、不准备Flutter或执行SDK源码',async t=>{
 const {directory,env}=fixture(t),calls=[];writeFileSync(join(directory,'pubspec.yaml'),pubspec);
 const selected=sdkVersion('citizensdk','2.0.7',70);
 selected.proof.assets=[{name:'citizensdk-android-2.0.7.zip',sha256:'a'.repeat(64)}];selected.release.body=JSON.stringify(selected.proof);
 selected.release.assets=['zip','json','sha256'].map(suffix=>({label:'',state:'uploaded',name:'citizensdk-android-2.0.7.'+suffix}));
 const failure=Error('合成SDK下载失败');
 const execute=(command,args)=>{calls.push(command);assert.equal(command,'gh');if(args[0]==='release')throw failure;return JSON.stringify([selected.release]);};
 await assert.rejects(assembleProject({...env,PLATFORM:'android',GITHUB_ACTIONS:'true',GITHUB_WORKSPACE:directory},{execFileSync:execute}),error=>error===failure);
 assert.deepEqual(calls,['gh','gh']);
});

test('塔塔自动化下一轮读取新版正式发布，不访问相邻SDK工作区或Git锁',async()=>{
 let current=sdkVersion('citizensdk','2.0.2',20);const calls=[];
 const execute=(command,args)=>{assert.equal(command,'gh');calls.push(args);return JSON.stringify([current.release]);};
 const resolve=()=>resolveSDK({root:'/workspace/citizenapp',pubspec,environment:{PLATFORM:'android',GITHUB_ACTIONS:'true'},execute});
 const first=await resolve();current=sdkVersion('citizensdk','2.0.3',30);const next=await resolve();
 assert.equal(first.version,'2.0.2');assert.equal(next.version,'2.0.3');assert.notEqual(first.ref,next.ref);
 assert.ok(calls.every(args=>args[0]==='api'&&args[1].includes('/releases?')));
 for(const environment of [{},{PLATFORM:'apple'},{PLATFORM:'windows'}])await assert.rejects(resolveSDK({root:'/workspace',pubspec,environment,execute:()=>assert.fail('错误平台不访问远端')}),/明确Android或iOS/);
});

test('本机安装跳过宿主MLS仍生成Android平台库', async t => {
    const work=fixture(t).directory, project=join(work,'target/build/21-1/project');
    const target=join(work,'rust'), release=join(target,'aarch64-linux-android/release'), calls=[];
    mkdirSync(release,{recursive:true});
    writeFileSync(join(release,'libmls.so'),'原平台库');
    await buildMls({project,work,platform:'android',
        environment:{CARGO_TARGET_DIR:target,ANDROID_HOME:'/fixture/android'},
        execute:async(_,args)=>calls.push(args[args.indexOf('--target')+1])});
    assert.deepEqual(calls,['aarch64-linux-android']);
    assert.equal(readFileSync(join(project,'android/app/src/main/jniLibs/arm64-v8a/libmls.so'),'utf8'),'原平台库');
    assert.equal(existsSync(join(work,'mls/host')),false);
});

for (const product of ['citizensdk']) {
    test(product+'分页后按数值版本选择最新正式包，忽略草稿、预发布和无效回执',async()=>{
        const latest=sdkVersion(product,'1.0.10',10,2),older=sdkVersion(product,'1.0.2',200),invalid=sdkVersion(product,'9.0.0',40);
        const pages=[
          Array.from({length:100},()=>({...invalid.release,draft:true})),
          [older.release,latest.release,{...invalid.release,prerelease:true},
           {...invalid.release,published_at:null},{...invalid.release,body:'invalid JSON'},
           sdkVersion('other','9.0.0',41).release,sdkVersion(product,'invalid',42).release,
           {...invalid.release,body:JSON.stringify({product_id:product,platform:'android',software_version:'9.0.0'})}]
        ],calls=[];
        const selected=await selectSDKRelease(product,'android',async path=>{
          calls.push(path);return pages[calls.length-1];
        });
        assert.equal(selected.release,latest.release);
        assert.equal(selected.proof.git_commit_sha,latest.run.head_sha);
        assert.deepEqual(calls,['releases?per_page=100&page=1','releases?per_page=100&page=2']);
    });
    test(product+'正式版选择独立于历史Run保留，缺失或失败Run不能触发旧版回退',async()=>{
        const latest=sdkVersion(product,'1.0.2',20,2),older=sdkVersion(product,'1.0.1',10);
        const calls=[];
        const selected=await selectSDKRelease(product,'android',async path=>{
          calls.push(path);assert.ok(path.startsWith('releases?'),'禁止依赖被清理的生产Run');
          return [older.release,latest.release];
        });
        assert.equal(selected.release,latest.release);
        assert.deepEqual(calls,['releases?per_page=100&page=1']);
    });
    test(product+'正式回执的生产Run、attempt和源码身份均必须完整，错误来源不参与选择',async()=>{
        const latest=sdkVersion(product,'1.0.2',20,2),older=sdkVersion(product,'1.0.1',10);
        for(const change of [{producer_run_id:0},{producer_run_attempt:0},{git_commit_sha:'invalid'}]){
          const invalid={...latest.release,body:JSON.stringify({...latest.proof,...change})};
          const selected=await selectSDKRelease(product,'android',async()=>[older.release,invalid]);
          assert.equal(selected.release,older.release);
        }
        assert.equal((await selectSDKRelease(product,'android',async()=>[latest.release])).release,latest.release);
    });
    test(product+'无正式版或真实读取失败就停止，不以旧包掩盖错误',async()=>{
        await assert.rejects(selectSDKRelease(product,'android',async()=>[]),/没有可用/);
        const failure=Error('合成GitHub读取失败');
        await assert.rejects(selectSDKRelease(product,'android',async()=>{throw failure;}),error=>error===failure);
        const latest=sdkVersion(product,'1.0.2',20);
        for(const change of [{draft:true},{prerelease:true},{published_at:null}])
          await assert.rejects(selectSDKRelease(product,'android',async()=>[{...latest.release,...change}]),/没有可用/);
    });
}

test('新成功SDK版本发布后下一轮自动选新版本，本轮已选来源保持固定',async()=>{
    const older=sdkVersion('citizensdk','2.0.1',10),latest=sdkVersion('citizensdk','2.0.2',20);
    let releases=[older.release];
    const read=async path=>{
        if(path.startsWith('releases?'))return releases;
        return path.includes('/20/')?latest.run:older.run;
    };
    const current=await selectSDKRelease('citizensdk','android',read);
    releases=[...releases,latest.release];
    const next=await selectSDKRelease('citizensdk','android',read);
    assert.equal(current.proof.git_commit_sha,older.run.head_sha);
    assert.equal(next.proof.git_commit_sha,latest.run.head_sha);
});

// 直接执行App装配函数中的真实资源正文，不另建功能构建入口或复制实现。 / Directly execute the real resource body in the App assembly function, and do not build a separate function building entrance or copy the implementation.
test('App普通装配生成随包资源，库或资源工具失败不得继续', async () => {
    // 同一真实资源正文分别覆盖产品默认缓存、调用方显式缓存与自动化环境。 / The same real resource body covers the product default cache, caller explicit cache and automation environment respectively.
    for (const [environment, cache] of [
        [{}, join(root,'target/cache/npm')],
        [{NPM_CONFIG_CACHE:'/fixture/provided-cache'}, '/fixture/provided-cache'],
        [{npm_config_cache:'/fixture/lowercase-cache'}, '/fixture/lowercase-cache'],
        [{GITHUB_ACTIONS:'true'}, undefined],
    ]) {
        for (const failure of [null, 'npm', '/fixture/esbuild']) {
            const calls = [], preparations = [], error = new Error('合成工具失败');
            const result = prepareBundledResources('/fixture/project',{environment:{...environment,ESBUILD_BIN:'/fixture/esbuild'},execute:async (...args) => {
                calls.push(args);
                if (args[0] === failure) throw error;
            },patchWallet:assets => preparations.push(['wallet', assets])});
            if (failure) await assert.rejects(result, actual => actual === error);
            else await result;
            assert.equal(calls.length, failure === 'npm' ? 1 : 2);
            assert.deepEqual(preparations, failure === 'npm' ? [] : failure
                ? [['wallet', '/fixture/project/topup/web']]
                : [['wallet', '/fixture/project/topup/web']]);
            assert.deepEqual(calls[0].slice(0, 3), ['npm', ['ci', '--prefer-offline', '--ignore-scripts', '--no-audit', '--no-fund'], '/fixture/project/topup/web']);
            assert.equal(calls[0][4].npm_config_ignore_scripts, 'true');
            assert.equal(calls[0][4].npm_config_cache, cache);
            assert.equal(calls[0][4].npm_config_offline, undefined);
            if (calls.length === 2) {
                assert.equal(calls[1][0], '/fixture/esbuild');
                assert.ok(calls[1][1].includes('--outfile=metamask.js'));
                assert.equal(calls[1][2], '/fixture/project/topup/web');
            }
        }
    }
    const declaration = JSON.parse(readFileSync(join(root, 'topup/web/package.json')));
    for (const platform of ['ios', 'android']) {
        const workflow = readFileSync(join(root, '.github/workflows/' + platform + '.yml'), 'utf8');
        const tools=runnerStep(platform,'准备官方工具和本轮目录');
        assert.match(tools, /citizenapp[.]tools[.]esbuild/);
        assert.match(tools, /ESBUILD_BIN/);
        assert.doesNotMatch(workflow, /name: 准备本轮充值构建工具/);
    }
    assert.equal(declaration.citizenapp.tools.esbuild, '0.28.1');
});

for (const [platform, label, extensions] of [
    ['ios','iOS',['ipa','json']], ['android','Android',['apk','aab','json']],
]) test(platform + '共用入口核对正式附件数，数量错误时回滚本轮对象', t => {
    const directory = fixture(t).directory, artifact = join(directory,'artifact');
    mkdirSync(artifact);
    const name = '公民·' + label + '·v1.2.3';
    const assets = extensions.map(ext => ({name:ext,label:name + '.' + ext}));
    for (const asset of assets) writeFileSync(join(artifact,asset.label),asset.name);
    writeFileSync(join(directory,'proof.json'),'{}');
    writeFileSync(join(directory,'pubspec.yaml'),'version: 1.2.3+1\n');
    const calls = join(directory,'gh-calls.jsonl'), output = join(directory,'version-output');
    writeFileSync(join(directory,'bin/gh'),'#!'+process.execPath+'\n'+String.raw`
const fs = require('node:fs');
const a = process.argv.slice(2), env = process.env;
fs.appendFileSync(env.CALLS, JSON.stringify(a) + '\n');
const assets = JSON.parse(env.ASSETS);
const [command, action] = a;
const out = value => console.log(JSON.stringify(value));
if (command === 'api' && a.includes('--slurp')) {
  const rolledBack=env.WRONG_COUNT==='true'&&fs.readFileSync(env.CALLS,'utf8').includes('"edit"');
  out([rolledBack?[{id:77,tag_name:env.TAG,target_commitish:env.GITHUB_SHA,body:JSON.stringify({run_id:20})}]:[]]);
}
else if (command === 'api' && action.endsWith('/releases?per_page=100&page=1')) out([]);
else if (command === 'api' && a.some(v => v.includes('/releases/tags/'))) {
  out({draft:false, prerelease:false, published_at:'published', name:env.TAG, tag_name:env.TAG,
    target_commitish:env.GITHUB_SHA, assets:env.WRONG_COUNT==='true'?assets.slice(1):assets});
} else if (command === 'api' && a.some(v => v.includes('/git/ref/tags/'))) out({object:{type:'commit',sha:env.GITHUB_SHA}});
else if (command === 'api' && (a.includes('POST') || a.includes('DELETE'))) out({});
else if (command === 'release' && action === 'view') out({assets});
else if (command === 'release' && action === 'download') fs.writeFileSync(a.at(-1),a[a.indexOf('--pattern')+1]);
else if (command !== 'release' || !['create','edit'].includes(action)) throw Error('未登记的替身 gh 调用');
`,{mode:0o700});
    const env={PATH:join(directory,'bin')+':'+dirname(process.execPath)+':/usr/bin:/bin',PLATFORM:platform,
        WORK:directory,RUNNER_TEMP:directory,GITHUB_OUTPUT:output,GITHUB_REPOSITORY:'crcfrcn/citizenapp',
        GITHUB_SHA:'a'.repeat(40),GITHUB_RUN_ID:'20',CITIZENAPP_VERSION:'1.2.3',TAG:name,CALLS:calls,ASSETS:JSON.stringify(assets)};
    const invoke=(wrong=false)=>spawnSync('bash',['-euo','pipefail','-c',runnerStep(platform,'创建正式Tag和Release并逐件回读')],
        {cwd:root,encoding:'utf8',env:{...env,WRONG_COUNT:String(wrong)}});
    const program=versionProgram(platform);
    const version=()=>spawnSync('bash',['-c','node --input-type=module >> "$GITHUB_OUTPUT"'],
        {cwd:directory,encoding:'utf8',input:program,env:{...env,PLATFORM:platform}});
    const calculated=version();assert.equal(calculated.status,0,calculated.stderr);
    assert.equal(readFileSync(output,'utf8'),'version=1.2.3\n');
    writeFileSync(join(directory,'pubspec.yaml'),'version: 01.2.3+1\n');
    const invalid=version();assert.notEqual(invalid.status,0);assert.match(invalid.stderr,/公民本轮版本无效/);
    assert.equal(readFileSync(output,'utf8'),'version=1.2.3\n','无效版本不能写出第二个结果');
    writeFileSync(join(directory,'pubspec.yaml'),'version: 1.2.3+1\n');
    const release=invoke();assert.equal(release.status,0,release.stderr);
    rmSync(join(directory,'readback'),{recursive:true});
    writeFileSync(calls,'');
    const failed=invoke(true);assert.notEqual(failed.status,0);
    const recorded=readFileSync(calls,'utf8').trim().split('\n').map(JSON.parse);
    assert.ok(recorded.some(a=>a.includes('DELETE')&&a.some(v=>v.endsWith('/releases/77'))));
    assert.ok(recorded.some(a=>a.includes('DELETE')&&a.some(v=>v.includes('/git/refs/tags/'))));
});

// 直接执行共用清理脚本；gh替身只操作本轮JSON现场，不访问网络。 / Directly execute the shared cleaning script; gh double only operates this round of JSON workspace and does not access the network.
function cleanupGithub() {
    const fs = require('node:fs');
    const path = process.env.CLEANUP_STATE;
    const state = JSON.parse(fs.readFileSync(path, 'utf8'));
    const args = process.argv.slice(2);
    fs.appendFileSync(process.env.CLEANUP_CALLS, JSON.stringify(args) + '\n');
    const missing = (status = 404) => {
        if(status===404 && state.readback?.[request]>0){state.readback[request]--;save();status=200;}
        const end=state.crlf?'\r\n':'\n';
        if(state.proxy)process.stdout.write('HTTP/1.1 200 Connection established'+end+end);
        process.stdout.write('HTTP/2.0 ' + status + (state.reason?' Not Found':'') + end);
        process.exit(status === 404 ? 4 : status === 200 ? 0 : 7);
    };
    const save = () => fs.writeFileSync(path, JSON.stringify(state));
    const owner = artifact => artifact.workflow_run?.id ?? state.artifactOwners?.[artifact.id];
    if (args[0] === 'run' && args[1] === 'delete') {
        const id = Number(args[2]);
        state.runs = state.runs.filter(run => run.id !== id);
        if (!state.keepArtifacts) state.artifacts = state.artifacts.filter(a => owner(a) !== id);
        save();
        return;
    }
    if (args[0] !== 'api') process.exit(90);
    const request = args.at(-1).replace('repos/crcfrcn/citizenapp/', '').split('?')[0];
    const method = args.includes('--method') ? args[args.indexOf('--method') + 1] : 'GET';
    if(method==='GET' && state.network===request)process.exit(1);
    if (method === 'GET' && state.denied?.[request]) missing(state.denied[request]);
    let value;
    if (request.startsWith('actions/workflows/')) value = {workflow_runs: state.runs};
    else if (request === 'releases') value = state.releases;
    else if (request === 'actions/caches') value = {actions_caches: state.caches};
    else if (request === 'actions/artifacts') value = {artifacts: state.artifacts};
    else if (/^actions\/runs\/[0-9]+\/artifacts$/u.test(request)) {
        const id = Number(request.split('/')[2]);
        value = {artifacts:state.artifacts.filter(a => owner(a) === id)};
    } else if (/^actions\/artifacts\/[0-9]+$/u.test(request)) {
        value = state.artifacts.find(a => a.id === Number(request.split('/')[2]));
        if (!value) missing();
    }
    else if (request.startsWith('git/matching-refs/tags/')) {
        const prefix = decodeURIComponent(request.slice('git/matching-refs/tags/'.length));
        value = Object.entries(state.tags).filter(([tag]) => tag.startsWith(prefix))
            .map(([tag, object]) => ({ref:'refs/tags/' + tag, object}));
    } else if (/^git\/refs?\/tags\//u.test(request)) {
        const tag = decodeURIComponent(request.replace(/^git\/refs?\/tags\//u, ''));
        if (!state.tags[tag]) missing();
        if (method === 'DELETE') delete state.tags[tag];
        else value = {object:state.tags[tag]};
    } else if (/^releases\/[0-9]+$/u.test(request)) {
        const id = Number(request.split('/')[1]);
        value = state.releases.find(release => release.id === id);
        if (!value) missing();
        if (method === 'DELETE' && state.undeletedRelease !== id) state.releases = state.releases.filter(r => r.id !== id);
    } else if (/^actions\/runs\/[0-9]+(?:\/logs)?$/u.test(request)) {
        const id = Number(request.split('/')[2]);
        value = [...state.runs, ...(state.foreignRuns ?? [])].find(run => run.id === id);
        if (!value) missing();
    } else if (/^actions\/caches\/[0-9]+$/u.test(request)) {
        const id = Number(request.split('/')[2]);
        if (method !== 'DELETE') process.exit(91);
        if (!state.keepCaches) state.caches = state.caches.filter(cache => cache.id !== id);
    } else process.exit(92);
    if (method === 'DELETE') { save(); return; }
    if (args.includes('--silent')) process.stdout.write('HTTP/2.0 200\n');
    else process.stdout.write(JSON.stringify(args.includes('--slurp') ? [value] : value));
}
function cleanupCase(t, platform) {
    const base = join(root, 'target/test');
    mkdirSync(base, {recursive:true});
    const directory = mkdtempSync(join(base, 'cleanup-'));
    t.after(() => rmSync(directory, {recursive:true, force:true}));
    mkdirSync(join(directory, 'bin'));
    writeFileSync(join(directory, 'bin/gh'), '#!' + process.execPath + '\n(' + cleanupGithub.toString() + ')();\n', {mode:0o700});
    const label = platform === 'ios' ? 'iOS' : 'Android';
    const sha = id => id.toString(16).padStart(2, '0').repeat(20);
    const run = (id, status, conclusion) => ({id,status,conclusion,run_number:id,head_sha:sha(id),run_attempt:1,
        display_title:'公民·' + label + '·' + id});
    const release = id => ({id:id + 100,tag_name:'公民·' + label + '·v1.0.' + id,target_commitish:sha(id),
        body:JSON.stringify({product_id:'citizenapp',platform,version:'1.0.' + id,source_sha:sha(id),run_id:id,run_attempt:1}),
        draft:false,prerelease:false,published_at:'2026-01-'+String(id).padStart(2,'0')+'T00:00:00Z'});
    const state = {runs:[run(20,'in_progress',null),run(19,'in_progress',null),run(18,'completed','failure'),
        run(11,'completed','failure'),run(10,'completed','success')],
        releases:[20,19,18,11,10].map(release), tags:{},
        caches:[10,20].map(id => ({id,key:'citizenapp-' + platform + '-source-' + id + '-1',ref:'refs/heads/main'})),
        artifacts:[10,20].map(id => ({id,workflow_run:{id}}))};
    for (const value of state.releases) state.tags[value.tag_name] = {type:'commit',sha:value.target_commitish};
    state.releases.push({id:999,tag_name:'另一个产品·v1.0.0',body:'not-owned'});
    state.tags['另一个产品·v1.0.0'] = {type:'commit',sha:sha(99)};
    state.caches.push({id:99,key:'citizenapp-other-source-99-1',ref:'refs/heads/main'});
    const file = join(directory, 'state.json'), calls = join(directory, 'calls.jsonl');
    const workflow = readFileSync(join(root, '.github/workflows/' + platform + '.yml'), 'utf8');
    assert.equal(workflow.includes('删除本平台旧记录及附属数据并回查'), false);
    const section = workflow.slice(workflow.indexOf('  cleanup:\n'));
    assert.ok(section.includes('await cleanup(process.env.PLATFORM,process.env)'));
    assert.ok(section.includes('ref: ${{ github.sha }}'));
    assert.ok(section.includes('persist-credentials: false'));
    return {state,release,sha,execute(result='success') {
        writeFileSync(file, JSON.stringify(state));
        writeFileSync(calls, '');
        const completed = spawnSync(process.execPath, ['--input-type=module','-e',
             `import {cleanup} from ${JSON.stringify(pathToFileURL(join(root,'lib/test/run.mjs')).href)};await cleanup(process.env.PLATFORM,process.env);`], {cwd:directory,encoding:'utf8',
            env:{...process.env,PATH:join(directory,'bin') + ':/usr/bin:/bin',GH_TOKEN:'',GITHUB_TOKEN:'',
                GITHUB_REPOSITORY:'crcfrcn/citizenapp',GITHUB_RUN_ID:'20',PLATFORM:platform,RESULT:result,
                CLEANUP_STATE:file,CLEANUP_CALLS:calls}});
        return {...completed,state:JSON.parse(readFileSync(file,'utf8')),
            calls:readFileSync(calls,'utf8').trim().split('\n').filter(Boolean).map(JSON.parse)};
    }};
}
for (const platform of ['ios', 'android']) {
    test(platform + '清理按Run回执保护当前Release，编号显示名不作为Tag', t => {
        const f = cleanupCase(t,platform), r = f.execute();
        assert.equal(r.status,0,r.stderr);
        assert.deepEqual(r.state.runs.map(v => v.id),[20,19,18]);
        assert.deepEqual(r.state.releases.map(v => v.id),[120,119,999]);
        assert.deepEqual(r.state.caches.map(v => v.id),[20,99]);
        assert.deepEqual(r.state.artifacts.map(v => v.id),[20]);
        assert.ok(r.state.tags['另一个产品·v1.0.0']);
        Object.assign(f.state,r.state);
        const repeated = f.execute();
        assert.equal(repeated.status,0,repeated.stderr);
        assert.ok(repeated.calls.every(args => !args.includes('DELETE') && args[0] !== 'run'));
    });
    test(platform + '失败或取消保留上一成功、当前失败及活动Run', t => {
        const f = cleanupCase(t,platform), r = f.execute('failure');
        assert.equal(r.status,0,r.stderr);
        assert.deepEqual(r.state.runs.map(v => v.id),[20,19,10]);
        assert.deepEqual(r.state.releases.map(v => v.id),[119,110,999]);
    });
    test(platform + '按 Run 清理归属字段为空的旧附件并以附件 ID 回查', t => {
        const f = cleanupCase(t,platform);
        f.state.artifacts.push({id:501,workflow_run:null},{id:502,workflow_run:null});
        f.state.artifactOwners={501:10};
        const r=f.execute();
        assert.equal(r.status,0,r.stderr);
        assert.deepEqual(r.state.artifacts.map(a=>a.id),[20,502]);
        assert.ok(r.calls.some(args=>args.includes('--silent')&&args.at(-1).endsWith('/actions/artifacts/501')));
    });
    test(platform + '最新终态按官方run_number选择，不依赖列表顺序或ID大小', t => {
        const f = cleanupCase(t,platform);
        f.state.runs.find(run => run.id === 11).run_number = 99;
        f.state.runs.reverse();
        const r = f.execute();
        assert.equal(r.status,0,r.stderr);
        assert.deepEqual(r.state.runs.map(v => v.id).sort((a,b) => a-b),[11,19,20]);
    });
    test(platform + 'Run已真实404的旧Release按原回执清理', t => {
        const f = cleanupCase(t,platform), release = f.release(6);
        f.state.releases.unshift(release);
        f.state.tags[release.tag_name] = {type:'commit',sha:f.sha(6)};
        const r = f.execute();
        assert.equal(r.status,0,r.stderr);
        assert.ok(!r.state.releases.some(v => v.id === release.id));
        assert.equal(r.state.tags[release.tag_name],undefined);
    });
    test(platform + '旧Release的Tag已404仍能清理且回查', t => {
        const f = cleanupCase(t,platform), release = f.release(6);
        f.state.releases.unshift(release);
        const r = f.execute();
        assert.equal(r.status,0,r.stderr);
        assert.ok(!r.state.releases.some(v => v.id === release.id));
    });
    for (const status of [403,500]) test(platform + '来源读取HTTP' + status + '不能冒充404', t => {
        const f = cleanupCase(t,platform), release = f.release(6);
        f.state.releases.unshift(release);
        f.state.tags[release.tag_name] = {type:'commit',sha:f.sha(6)};
        f.state.denied = {'actions/runs/6':status};
        const r = f.execute();
        assert.notEqual(r.status,0);
        assert.ok(r.state.releases.some(v => v.id === release.id));
        assert.ok(r.calls.every(args => !args.includes('DELETE') && args[0] !== 'run'));
    });
    test(platform + '仍存在但不属于当前Workflow的来源禁止认领', t => {
        const f = cleanupCase(t,platform), release = f.release(6);
        f.state.releases.unshift(release);
        f.state.foreignRuns = [{id:6}];
        const r = f.execute();
        assert.notEqual(r.status,0);
        assert.ok(r.state.releases.some(v => v.id === release.id));
    });
    for (const kind of ['receipt','source','tag']) test(platform + kind + '归属错误保留目标对象', t => {
        const f = cleanupCase(t,platform), release = f.state.releases[0];
        if (kind === 'receipt') release.body = '{}';
        if (kind === 'source') release.target_commitish = f.sha(99);
        if (kind === 'tag') {
            const old = f.state.releases.find(v => v.id === 110);
            f.state.tags[old.tag_name].sha = f.sha(99);
        }
        const r = f.execute();
        assert.notEqual(r.status,0);
        assert.ok(r.state.releases.some(v => v.id === (kind === 'tag' ? 110 : 120)));
    });
    test(platform + '无回执孤立Tag不按显示名猜归属', t => {
        const f = cleanupCase(t,platform), tag = f.release(6).tag_name;
        f.state.tags[tag] = {type:'commit',sha:f.sha(6)};
        const r = f.execute();
        assert.notEqual(r.status,0);
        assert.ok(r.state.tags[tag]);
        assert.ok(!r.calls.some(args => args.includes('DELETE') && args.at(-1).includes(encodeURIComponent(tag))));
    });
    for(const format of ['crlf','reason','proxy'])test(platform+'删除回查接受实际HTTP头格式：'+format,t=>{
        const f=cleanupCase(t,platform);f.state[format]=true;const r=f.execute();assert.equal(r.status,0,r.stderr);
    });
    test(platform+'删除后短暂200只读复查到404，不重复删除',t=>{
        const f=cleanupCase(t,platform);f.state.artifacts.push({id:11,workflow_run:{id:11}});f.state.readback={'actions/artifacts/11':2};
        const r=f.execute();assert.equal(r.status,0,r.stderr);
        const reads=r.calls.filter(a=>a.includes('GET')&&a.at(-1).endsWith('/actions/artifacts/11'));assert.equal(reads.length,3);
        assert.equal(r.calls.filter(a=>a[0]==='run'&&a[1]==='delete'&&a[2]==='11').length,1);
    });
    for(const status of [403,500])test(platform+'删除回查HTTP'+status+'立即失败且不伪装404',t=>{
        const f=cleanupCase(t,platform);f.state.artifacts.push({id:11,workflow_run:{id:11}});f.state.denied={'actions/artifacts/11':status};
        const r=f.execute();assert.notEqual(r.status,0);assert.match(r.stderr,new RegExp('HTTP '+status));assert.equal(r.calls.filter(a=>a.includes('GET')&&a.at(-1).endsWith('/actions/artifacts/11')).length,1);
    });
    test(platform+'删除回查网络失败不能视为对象不存在',t=>{
        const f=cleanupCase(t,platform);f.state.artifacts.push({id:11,workflow_run:{id:11}});f.state.network='actions/artifacts/11';
        const r=f.execute();assert.notEqual(r.status,0);assert.match(r.stderr,/HTTP unknown/);
    });
    for (const remaining of ['release','cache','artifact']) test(platform + remaining + '删除未实际完成必须失败', t => {
        const f = cleanupCase(t,platform);
        if (remaining === 'release') f.state.undeletedRelease = 111;
        if (remaining === 'cache') f.state.keepCaches = true;
        if (remaining === 'artifact') f.state.keepArtifacts = true;
        const r = f.execute();
        assert.notEqual(r.status,0);
    });
}

// 执行共享产物核验函数，验证缺类、缺字段及工具失败都会阻断交付。 / Execute the shared artifacts verification function, and the failure to verify missing classes, missing fields and tools will block the delivery.
test('最终Android APK的JNI Unit类与单例按实际DEX定义核验', async () => {
    const {verifyAndroidRuntime} = await import('./run.mjs');
    const environment={ANDROID_HOME:'/owned/android'};
    const good='.class public final Lkotlin/Unit;\n.field public static final INSTANCE:Lkotlin/Unit;\n';
    let calls=0;
    await verifyAndroidRuntime('/owned/artifact/app.apk',environment,async(command,args,cwd,capture,env)=>{
        calls++;assert.equal(command,'/owned/android/cmdline-tools/latest/bin/apkanalyzer');
        assert.deepEqual(args,['dex','code','--class','kotlin.Unit','/owned/artifact/app.apk']);
        assert.equal(cwd,'/owned/artifact');assert.equal(capture,true);assert.equal(env,environment);return good;
    });
    assert.equal(calls,1);
    for(const bad of ['kotlin.Unit INSTANCE', '.class public final Lkotlin/Unit;\n', '.field public static final INSTANCE:Lkotlin/Unit;\n', '.class public final Lkotlin/Unit;\n.field public final INSTANCE:Lkotlin/Unit;\n']) {
        await assert.rejects(verifyAndroidRuntime('/owned/app.apk',environment,async()=>bad),/缺少JNI/);
    }
    const failure=Error('synthetic tool failure');
    await assert.rejects(verifyAndroidRuntime('/owned/app.apk',environment,async()=>{throw failure;}),e=>e===failure);
});

for(const mode of ['missing-class','missing-field','error']) {
    test(`Android最终DEX核验${mode}失败时不复制APK交付`,t=>{
        const value=fixture(t);value.env.DEX_MODE=mode;
        const result=spawnSync(process.execPath,compileFixtureArgs('android'),{env:value.env,encoding:'utf8'});
        assert.notEqual(result.status,0);
        assert.match(result.stderr,mode==='error'?/Android JNI产物核验失败/:/缺少JNI/);
        assert.equal(existsSync(join(value.env.WORK,'artifact','公民·Android·v1.2.3.apk')),false);
        assert.equal(existsSync(join(value.env.WORK,'build-active.json')),false);
    });
}

// 只检查本产品交付，不引入控制台实现或真实签名资料。 / Only check the delivery of this product, and do not introduce the console implementation or real signature data.
test('Apple签名清单包含嵌套代码和产品明确的主程序权限',async()=>{
 const fs=await import('node:fs'),path=await import('node:path');
 const {appleSigning}=await import('./run.mjs');
 const parent=path.join(path.dirname(new URL(import.meta.url).pathname),'../../target/test');
 fs.mkdirSync(parent,{recursive:true});const work=fs.mkdtempSync(path.join(parent,'signing-'));
 try{
  const app=path.join(work,'Fixture.app'),framework=path.join(app,'Frameworks/Fixture.framework');
  fs.mkdirSync(framework,{recursive:true});fs.writeFileSync(path.join(framework,'library.dylib'),'fixture');
  fs.symlinkSync(framework,path.join(app,'linked'));
  const plan=appleSigning(app,'/owned/product.entitlements');
  assert.deepEqual(plan.at(-1),{path:'.',entitlements:'/owned/product.entitlements'});
  assert.ok(plan.some(item=>item.path==='Frameworks/Fixture.framework'));
  assert.ok(plan.some(item=>item.path==='Frameworks/Fixture.framework/library.dylib'));
  assert.ok(plan.every(item=>!item.path.startsWith('linked')));
  assert.equal(appleSigning(app).at(-1).entitlements,null);
  assert.throws(()=>appleSigning(path.join(work,'missing')));
 }finally{fs.rmSync(work,{recursive:true,force:true});}
});


// 原生选择清单必须指向真实用例，防止更名后仍派发一个不存在的历史测试。 / The native selection list must point to the real use case to prevent a non-existent historical test from being distributed after the name change.
test('iOS原生测试清单均指向现有唯一用例',()=>{
 const swift=readFileSync(join(root,'ios/tests.swift'),'utf8');
 for(const id of testSuites.ios.native){
  const name=id.split('/').at(-1);
  assert.equal([...swift.matchAll(new RegExp('func '+name+'\\s*\\(','g'))].length,1,id);
 }
});

// 合成工具与依赖只放本轮临时现场；旧执行缓存故意损坏且保持原样。 / Synthetic tools and dependencies are only placed in this round of temporary workspace; the old execution cache is deliberately damaged and kept as it is.
function gradleFixture(t){
 const work=mkdtempSync(join(root,'target/test/gradle-'));t.after(()=>rmSync(work,{recursive:true,force:true}));
 const donor=join(work,'donor'),distribution=join(donor,'wrapper/dists/gradle-9.1.0-bin/official');
 mkdirSync(join(distribution,'gradle-9.1.0/bin'),{recursive:true});
 writeFileSync(join(distribution,'gradle-9.1.0/bin/gradle'),'synthetic-installed-tool',{mode:0o700});
 writeFileSync(join(distribution,'gradle-9.1.0-bin.zip.ok'),'');
 const dependencies=join(donor,'caches/modules-2');mkdirSync(dependencies,{recursive:true});
 writeFileSync(join(dependencies,'dependency.jar'),'synthetic-dependency');
 for(const name of ['modules-2.lock','gc.properties'])writeFileSync(join(dependencies,name),'busy');
 mkdirSync(join(donor,'caches/9.1.0/kotlin-dsl/scripts/poison'),{recursive:true});
 writeFileSync(join(donor,'caches/9.1.0/kotlin-dsl/scripts/poison/metadata.bin'),'broken');
 const environment={HOME:work,FLUTTER_ROOT:join(work,'flutter'),GRADLE_USER_HOME:donor,GRADLE_RO_DEP_CACHE:'old-readonly-cache'};
 return {work,donor,dependencies,environment};
}
test('Android每轮独立Gradle现场，损坏执行缓存及锁不进入本轮，原缓存不修改',t=>{
 const f=gradleFixture(t),first={...f.environment},second={...f.environment};
 for(const [name,env] of [['first',first],['second',second]]){
  const home=prepareGradle(join(f.work,name),env,{homes:[f.donor]});
  assert.equal(env.GRADLE_USER_HOME,home);assert.equal(env.GRADLE_RO_DEP_CACHE,undefined);
  assert.equal(readFileSync(join(home,'caches/modules-2/dependency.jar'),'utf8'),'synthetic-dependency');
  for(const path of ['caches/9.1.0','daemon','caches/modules-2/modules-2.lock','caches/modules-2/gc.properties'])assert.equal(existsSync(join(home,path)),false);
  assert.equal(readFileSync(join(env.GRADLE_HOME,'bin/gradle'),'utf8'),'synthetic-installed-tool');
  assert.match(readFileSync(join(home,'gradle.properties'),'utf8'),/org.gradle.caching=false/);
  assert.match(env.GRADLE_OPTS,/-Dorg.gradle.configuration-cache=false/);
 }
 assert.notEqual(first.GRADLE_USER_HOME,second.GRADLE_USER_HOME);
 writeFileSync(join(first.GRADLE_USER_HOME,'first-only'),'owned');
 assert.equal(existsSync(join(second.GRADLE_USER_HOME,'first-only')),false);
 assert.equal(readFileSync(join(f.donor,'caches/9.1.0/kotlin-dsl/scripts/poison/metadata.bin'),'utf8'),'broken');
});
for(const failure of ['missing','unreadable'])test('Android依赖缓存'+failure+'不阻塞真实工具执行入口',t=>{
 const f=gradleFixture(t);if(failure==='missing')rmSync(f.dependencies,{recursive:true});
 const env={...f.environment};
 const home=prepareGradle(join(f.work,'build'),env,{homes:[f.donor],copy:()=>{throw Error('synthetic-cache-read-failure')}});
 assert.equal(existsSync(join(home,'caches/modules-2')),false);
 assert.equal(existsSync(join(env.GRADLE_HOME,'bin/gradle')),true);
 assert.equal(env.GRADLE_RO_DEP_CACHE,undefined);
});
test('Gradle真实工具缺失明确失败，不下载工具或使用其它版本',t=>{
 const f=gradleFixture(t);
 rmSync(join(f.donor,'wrapper'),{recursive:true});
 assert.throws(()=>prepareGradle(join(f.work,'build'),{...f.environment},{homes:[f.donor]}),/缺少已安装的Gradle 9.1.0官方工具/);
 assert.equal(existsSync(join(f.work,'build')),false);
});

// 核对完整 JSON 清单。链端金标的消费副本逐字节匹配其源文件。
test('金标名称、内容与完整集合必须跟随链端真源',()=>{
 const chain=process.env.CITIZENCHAIN_ROOT||join(root,'../citizenchain');
 for(const [directory,names]of [['user/test',['binary.json','domain.json']],['citizen/test',['account.json','institution_proposals.json']]])assert.deepEqual(readdirSync(join(root,directory),{recursive:true}).filter(name=>name.endsWith('.json')).sort(),names.sort(),directory);
 for(const [name,directory]of [['binary.json','user/test'],['domain.json','user/test'],['account.json','citizen/test']]){
  const source=readFileSync(join(chain,'runtime/genesis/gold',name));
  const value=JSON.parse(source);assert.ok(Array.isArray(value.vectors)&&value.vectors.length>0,name);
  assert.ok(readFileSync(join(root,directory,name)).equals(source),name+'副本漂移');
 }
});

test('双端无需交付输入，构建和产物使用工作流计算的版本',()=>{
 assert.equal('describeInputs' in productConfig,false);
 for(const platform of ['ios','android']){
  assert.deepEqual(describeAction({flow:'release',platform,inputs:{version:'1.2.3'}}),
   {repository:'crcfrcn/citizenapp',workflow:platform+'.yml',ref:'main',inputs:{}});
  const text=readFileSync(join(root,'.github/workflows',platform+'.yml'),'utf8');
  assert.match(text,/^  workflow_dispatch: \{\}$/mu);
  assert.doesNotMatch(text,/inputs\.version|CITIZENAPP_REQUESTED_VERSION/u);
  assert.match(text,/run-name: 公民·(?:iOS|Android)·\$\{\{ github\.run_number \}\}/u);
  assert.match(text,/^  compile:\n    needs: version[\s\S]*?name: 公民·(?:iOS|Android)·v\$\{\{ needs\.version\.outputs\.version \}\}/mu);
  assert.match(text,/CITIZENAPP_VERSION: \$\{\{ needs\.version\.outputs\.version \}\}/u);
 }
});

// 实际文件输入覆盖正常准备、缺件和独占现场边界，不调用下载或拼装旧组件。 / The actual file input covers the boundaries of normal preparation, missing parts and exclusive workspace, and does not call to download or assemble old components.
test('宿主输入唯一准备入口交付原锁Isar、链金标及显式SDK夹具',async t=>{
 const work=realpathSync(mkdtempSync(join(root,'target/test/inputs-')));t.after(()=>rmSync(work,{recursive:true,force:true}));
 const packageRoot=join(work,'pub/isar'),chain=join(work,'chain'),sdk=join(work,'ffi.dylib');
 mkdirSync(join(work,'project/.dart_tool'),{recursive:true});mkdirSync(join(packageRoot,'macos'),{recursive:true});mkdirSync(join(chain,'runtime/genesis/gold'),{recursive:true});
 writeFileSync(join(packageRoot,'macos/libisar.dylib'),'synthetic-original');writeFileSync(sdk,'synthetic-sdk');
 writeFileSync(join(work,'project/.dart_tool/package_config.json'),JSON.stringify({packages:[{name:'isar_community_flutter_libs',rootUri:pathToFileURL(packageRoot+'/').href}]}));
 for(const name of ['permission.json','scale.json'])writeFileSync(join(chain,'runtime/genesis/gold',name),'{}');
 const env={WORK:work,PLATFORM:'ios',FLUTTER_ROOT:join(work,'flutter'),CITIZENCHAIN_ROOT:chain,CITIZENSDK_TEST_LIBRARY:sdk};
 const execute=async()=>assert.fail('完整输入不能访问外部来源');
 const result=await prepareTestInputs(env,{execute});assert.equal(result.ISAR_CORE_LIB_PATH,join(work,'libisar.dylib'));assert.equal(result.CITIZENCHAIN_ROOT,chain);assert.equal(result.PLATFORM,'ios');assert.equal(env.ISAR_CORE_LIB_PATH,undefined);
 assert.equal(readFileSync(result.ISAR_CORE_LIB_PATH,'utf8'),'synthetic-original');
 const missing={...env};delete missing.CITIZENSDK_TEST_LIBRARY;await assert.rejects(prepareTestInputs(missing,{execute}),{code:'TEST_INPUT',message:/not_ready/});
 await assert.rejects(prepareTestInputs({...env,PLATFORM:''},{execute}),/明确平台/);
 rmSync(join(chain,'runtime/genesis/gold/scale.json'));await assert.rejects(prepareTestInputs(env,{execute}),/ENOENT/);
});

test('App按目标平台选择正式SDK，iOS只取ios且旧Apple和其它高版本不干扰',async()=>{
 const releases=['android','ios','apple','macos','windows','linux-arm','sdk'].map((platform,index)=>{
  const row=sdkVersion('citizensdk',platform==='ios'?'2.0.0':'9.0.'+index,index+1);
  return {...row.release,body:JSON.stringify({...JSON.parse(row.release.body),platform})};
 });
 for(const [target,platform]of [['ios','ios'],['android','android']]){
  const selected=await resolveSDK({root:'/workspace/citizenapp',pubspec,environment:{GITHUB_ACTIONS:'true',PLATFORM:target},execute:()=>JSON.stringify(releases)});
  assert.equal(selected.selected.proof.platform,platform);
 }
 for(const platform of ['sdk','apple','unknown'])await assert.rejects(selectSDKRelease('citizensdk',platform,async()=>assert.fail('平台无效不得读取发布列表')),/SDK平台无效/);
 const source=readFileSync(join(root,'lib/test/run.mjs'),'utf8');
 assert.doesNotMatch(source,/SDK_VALIDATION|SDK_PRIVATE_HEADER|\.github\/workflows\/sdk\.yml/u);
 assert.doesNotMatch(source,/scripts\/automation[.]mjs/u);
 assert.match(source,/system\/test\/sdk[.]cc/u);
 assert.match(source,/proof[.]git_commit_sha/u);
});


// 使用标准ZIP及SDK公开发布回执，验证App消费原生发行包；不调用SDK业务或物理设备。
function sdkBundleFixture(t,platform='android',mode='normal') {
 const directory=mkdtempSync(join(root,'target/test/sdk-bundle-'));t.after(()=>rmSync(directory,{recursive:true,force:true}));
 const producer=join(directory,'producer'),files=join(directory,'files');mkdirSync(producer);mkdirSync(files);
 writeFileSync(join(directory,'pubspec.yaml'),pubspec);
 const selected=sdkVersion('citizensdk','2.0.2',20),stem='citizensdk-'+platform+'-2.0.2',archive=stem+'.zip';
 const required=platform==='android'?['maven/org/citizen/sdk/citizensdk/2.0.2/citizensdk-2.0.2.aar','maven/org/citizen/sdk/citizensdk/2.0.2/citizensdk-2.0.2.pom']:['CitizenSDK.xcframework/Info.plist'];
 for(const file of mode==='missing'?['LICENSE']:required){mkdirSync(dirname(join(producer,file)),{recursive:true});writeFileSync(join(producer,file),'public-native-fixture');}
 if(mode==='link')symlinkSync('/outside',join(producer,'escape'));
 if(mode==='traversal'){writeFileSync(join(directory,'outside.bin'),'synthetic');execFileSync('/usr/bin/zip',['-q',join(files,archive),'../outside.bin'],{cwd:producer});}
 else execFileSync('/usr/bin/zip',['-q','-r','-y',join(files,archive),'.'],{cwd:producer});
 const digest=createHash('sha256').update(readFileSync(join(files,archive))).digest('hex');
 selected.proof.platform=platform;selected.proof.assets=[{name:archive,sha256:digest}];selected.release.body=JSON.stringify(selected.proof);
 selected.release.tag_name='公民SDK·'+(platform==='ios'?'iOS':'Android')+'·v2.0.2';
 selected.release.assets=['zip','json','sha256'].map(suffix=>({name:stem+'.'+suffix,label:'',state:'uploaded'}));
 writeFileSync(join(files,stem+'.json'),JSON.stringify(selected.proof));
 writeFileSync(join(files,stem+'.sha256'),digest+'  '+archive+'\n'+createHash('sha256').update(readFileSync(join(files,stem+'.json'))).digest('hex')+'  '+stem+'.json\n');
 const calls=[];
 const execute=(command,args,options)=>{
  calls.push([command,...args]);
  if(command==='gh'){
   if(args[0]==='api')return JSON.stringify([selected.release]);
   const name=args[args.indexOf('--pattern')+1],output=args[args.indexOf('--output')+1];copyFileSync(join(files,name),output);
   if(mode==='tamper'&&name===archive)writeFileSync(output,'altered');
   return '';
  }
  assert.equal(options.env.GH_TOKEN,undefined);assert.equal(options.env.GITHUB_TOKEN,undefined);
  return execFileSync(command,args,options);
 };
 return {directory,files,stem,selected,calls,execute};
}
for(const platform of ['android','ios'])test(platform+'塔塔自动化按真实附件名消费同平台正式包并固定来源',async t=>{
 const f=sdkBundleFixture(t,platform),results=[];
 const environment={PLATFORM:platform,GITHUB_ACTIONS:'true',GH_TOKEN:'synthetic',GITHUB_TOKEN:'synthetic'};
 for(const round of [1,2]){
  const work=join(f.directory,'cloud-'+round);mkdirSync(work);
  const value=await prepareSDK({root:f.directory,work,environment,execute:f.execute});results.push(value);
  assert.equal(value.version,'2.0.2');assert.equal(value.selected.proof.platform,platform);
  assert.equal(JSON.parse(readFileSync(join(work,'sdk-sources.json'),'utf8')).citizensdk.git_commit_sha,value.ref);
 }
 assert.equal(results[0].ref,results[1].ref);assert.equal(results[0].selected.release.id,results[1].selected.release.id);
 assert.equal(f.calls.filter(args=>args[0]==='gh'&&args[1]==='api').length,2);
 assert.equal(f.calls.filter(args=>args[0]==='gh'&&args[1]==='release').length,6);
 assert.ok(!f.calls.some(args=>args[0]==='git'||args.some(value=>String(value).includes('scripts/automation.mjs'))));
});
test('正式SDK选版及下载保留塔塔自动化调用方环境',async t=>{
  const f=sdkBundleFixture(t),work=join(f.directory,'work');mkdirSync(work);
  const environment={PLATFORM:'android',PATH:'/usr/bin:/bin',GH_TOKEN:'synthetic',GITHUB_ACTIONS:'true'};
  const calls=[];
  await prepareSDK({root:f.directory,work,environment,execute:(command,args,options)=>{
   if(command==='gh')calls.push(options.env);
   return f.execute(command,args,options);
  }});
  assert.equal(calls.length,4);
  for(const env of calls){
   assert.equal(env.PATH,environment.PATH);
   assert.equal(env.GH_TOKEN,'synthetic');
  }
  assert.equal(environment.PATH,'/usr/bin:/bin');
});
for(const [mode,reason]of [['tamper',/摘要不一致/],['missing',/平台组件缺失/],['link',/符号链接/],['traversal',/ZIP路径/]])test('SDK正式包明确拒绝'+mode+'且不回退其它版本',async t=>{
 const f=sdkBundleFixture(t,'android',mode),work=join(f.directory,'work');mkdirSync(work);
 await assert.rejects(prepareSDK({root:f.directory,work,environment:{PLATFORM:'android',GITHUB_ACTIONS:'true'},execute:f.execute}),reason);
 assert.equal(f.calls.filter(args=>args[0]==='gh'&&args[1]==='api').length,1);
 assert.equal(existsSync(join(work,'sdk-sources.json')),false);
});
test('SDK附件回执不符、缺件和重复附件均失败',async t=>{
 for(const mode of ['metadata','absent','duplicate']){
  const f=sdkBundleFixture(t),work=join(f.directory,'work');mkdirSync(work);
  if(mode==='metadata')writeFileSync(join(f.files,f.stem+'.json'),JSON.stringify({...f.selected.proof,platform:'ios'}));
  else if(mode==='absent')f.selected.release.assets.pop();
  else f.selected.release.assets.push(f.selected.release.assets[0]);
  await assert.rejects(prepareSDK({root:f.directory,work,environment:{PLATFORM:'android',GITHUB_ACTIONS:'true'},execute:f.execute}),/回执.*不一致|附件缺失或重复/);
 }
});
