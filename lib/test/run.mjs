// 按产品workspace发现并执行唯一测试计划，核对报告及显式设备输入。 / Discover and implement unique test plans according to the product workspace, check the report and explicit device input.

import {appendFileSync,readFileSync,readdirSync,existsSync,writeFileSync,realpathSync,statSync,lstatSync,cpSync,renameSync,unlinkSync,accessSync,constants,mkdtempSync,mkdirSync,rmSync,copyFileSync} from 'node:fs';
import {spawn,spawnSync,execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {resolve,join,dirname,relative,sep} from 'node:path';
import {fileURLToPath,pathToFileURL} from 'node:url';

import {testSuites,testArguments,performanceMetrics} from '../../scripts/config.mjs';
const root=fileURLToPath(new URL('../../',import.meta.url)).replace(/\/$/u,'');
import {chainRepository,sdkRepository} from '../../scripts/config.mjs';
const check=(condition,message)=>{if(!condition)throw Error(message);};
// 本机GUI不继承终端PATH；正式SDK选版与下载复用已安装的官方GitHub CLI。
const githubEnvironment=environment=>process.platform==='darwin'&&environment.GITHUB_ACTIONS!=='true'
 ?{...environment,PATH:'/opt/homebrew/bin:'+(environment.PATH||'/usr/bin:/bin')}:environment;
const api=(environment,path,repository,execute=execFileSync)=>JSON.parse(execute('gh',
 ['api','repos/'+repository+'/'+path],{env:environment,encoding:'utf8'}));
async function readReleases(read,product) {
    const releases=[];
    for(let page=1;;page++){
        const rows=await read('releases?per_page=100&page='+page);
        check(Array.isArray(rows),product+'正式Release列表无效');
        releases.push(...rows);
        if(rows.length<100) return releases;
    }
}

export async function prepareWhitepaper(project,{sourceRoot=root,work=dirname(project),environment=process.env,execute=run}={}){
 let source=environment.CITIZENCHAIN_WHITEPAPER_ROOT||resolve(sourceRoot,'../citizenchain');
 if(!existsSync(join(source,'CitizenChainWhitepaper.md'))&&!environment.CITIZENCHAIN_WHITEPAPER_ROOT){
  source=join(work,'whitepaper-source');
  await execute('git',['clone','--depth=1','--filter=blob:none','--sparse','--branch=main','https://github.com/'+chainRepository+'.git',source],sourceRoot,false,environment,'白皮书源码读取');
  await execute('git',['-C',source,'sparse-checkout','set','--no-cone','/CitizenChainWhitepaper.md','/assets/icons/whitepaper-node-diagram.svg','/assets/icons/whitepaper-reserve-architecture.svg'],sourceRoot,false,environment,'白皮书源码读取');
 }
 let markdown=readFileSync(join(source,'CitizenChainWhitepaper.md'),'utf8');
 if(!markdown.trim())throw Error('白皮书正文为空');
 for(const name of ['whitepaper-node-diagram.svg','whitepaper-reserve-architecture.svg']){
  const svg=readFileSync(join(source,'assets','icons',name));
  markdown=markdown.replaceAll('./assets/icons/'+name,'data:image/svg+xml;base64,'+svg.toString('base64'));
 }
 const output=join(project,'assets/documents/whitepaper.md');
 mkdirSync(dirname(output),{recursive:true});writeFileSync(output,markdown);return output;
}

export async function selectSDKRelease(product, platform, read) {
    if(!['android','ios','macos','windows','linux-arm'].includes(platform))throw Error('SDK平台无效');
    const releases = await readReleases(read, product);
    const candidates = releases.flatMap(release => {
        if (release.draft !== false || release.prerelease !== false || !release.published_at) return [];
        let proof;
        try { proof = JSON.parse(release.body); } catch { return []; }
        if (proof?.product_id !== product || proof.platform !== platform
            || !/^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/u.test(proof.software_version)
            || !/^[a-f0-9]{40}$/u.test(proof.git_commit_sha)
            || ![proof.producer_run_id, proof.producer_run_attempt].every(value => Number.isSafeInteger(value) && value > 0)) return [];
        return [{release, proof}];
    }).sort((a, b) => {
        const left = a.proof.software_version.split('.').map(BigInt);
        const right = b.proof.software_version.split('.').map(BigInt);
        for (let i = 0; i < 3; i++) if (left[i] !== right[i]) return left[i] > right[i] ? -1 : 1;
        return b.release.id - a.release.id;
    });
    if(!candidates.length)throw Error(product+'没有可用的正式SDK版本');
    return candidates[0];
}

// 本机只执行SDK公开的原生构建步骤；由SDK提供两种宿主共用的原生装配。
// Locally run only the SDK's public native build step, shared with the hosted build.
async function prepareLocalSDK({root,work,environment,execute}) {
 const platform=environment.PLATFORM;
 if(!['android','ios'].includes(platform))throw Error('App SDK需要明确Android或iOS平台');
 const name=sdkRepository.split('/')[1],sdk=resolve(root,'..',name);
 const env={...environment,RUSTUP_AUTO_INSTALL:'0'};
 delete env.GH_TOKEN;delete env.GITHUB_TOKEN;
 const run=(command,args,capture=false)=>execute(command,args,{cwd:sdk,env,encoding:'utf8',
  stdio:capture?['ignore','pipe','inherit']:'inherit'});
 const git=args=>run('git',args,true).trim();
 if(!existsSync(sdk)||realpathSync(sdk)!==sdk||git(['rev-parse','--show-toplevel'])!==sdk||
    git(['branch','--show-current'])!=='main'||git(['remote','get-url','origin'])!=='https://github.com/'+sdkRepository+'.git'){
  throw Error('本机SDK需要已配置的main主检出');
 }
 const ref=git(['rev-parse','HEAD']);
 if(!/^[0-9a-f]{40}$/u.test(ref))throw Error('本机SDK源码提交无效');
 const dirty=git(['status','--porcelain'])!=='';
 const manifest=readFileSync(join(sdk,'core/Cargo.toml'),'utf8');
 const version=/^version\s*=\s*"(\d+\.\d+\.\d+)"$/mu.exec(manifest)?.[1];
 if(!version)throw Error('本机SDK版本声明无效');
 if(!environment.FLUTTER_ROOT)throw Error('本机SDK缺少已配置的工具目录');
 const tools=dirname(environment.FLUTTER_ROOT),zxing=join(tools,'sources/zxing-cpp-3.1.1');
 if(!existsSync(join(zxing,'core/src/ZXingC.h')))throw Error('本机SDK缺少已安装的ZXing-C++ 3.1.1源码');
 const workflow=join(sdk,'.github/workflows',platform+'.yml');
 const {directory,recipe}=JSON.parse(run('/usr/bin/ruby',['-ryaml','-rjson','-e',
  'workflow = YAML.safe_load(File.read(ARGV.fetch(0))); '+
  'native = workflow.fetch("jobs").fetch("release").fetch("steps").select { |step| step["id"] == "native" }; '+
  'abort("SDK native step is missing or ambiguous") unless native.size == 1; '+
  'print JSON.generate(directory: workflow.fetch("env").fetch("SDK_DIR"), recipe: native.first.fetch("run"))',workflow],true));
 if(!/^[a-z]+$/u.test(directory)||!recipe.trim())throw Error('SDK原生构建声明无效');
 const output=join(work,'packages',name),build=join(work,'sdk-build');
 if(existsSync(output))throw Error('SDK本轮输出已存在');
 mkdirSync(join(build,'out'),{recursive:true});mkdirSync(dirname(output),{recursive:true});
 Object.assign(env,{SDK_DIR:directory,SDK_BUILD:build,SDK_VERSION:version,SDK_ZXING_ROOT:zxing,
  PYTHON:'/usr/bin/python3',CARGO_TARGET_DIR:join(build,'cargo'),
  PATH:[join(tools,'bin'),env.JAVA_HOME&&join(env.JAVA_HOME,'bin'),env.PATH||'/usr/bin:/bin'].filter(Boolean).join(':')});
 console.log('SDK本机源码：'+platform+'；提交 '+ref+(dirty?'；含工作区改动':''));
 run('/bin/bash',['-c',recipe]);
 renameSync(join(build,'out'),output);
 writeFileSync(join(work,'sdk-sources.json'),JSON.stringify({[name]:{source:'local_workspace',
  software_version:version,git_commit_sha:ref,working_tree_dirty:dirty}}));
 return {name,version,ref,output};
}

export async function resolveSDK({root,pubspec,environment=process.env,execute=execFileSync}) {
    const repository=sdkRepository,product=repository.split('/')[1],name=product,url='https://github.com/'+repository+'.git';
    if(!['android','ios'].includes(environment.PLATFORM))throw Error('App SDK需要明确Android或iOS平台');
    // 塔塔自动化按目标平台选一次正式Release。
    const selected=await selectSDKRelease(product,environment.PLATFORM,
        path=>api(githubEnvironment(environment),path,repository,execute));
    return {name,url,repository,product,selected,ref:selected.proof.git_commit_sha,version:selected.proof.software_version};
}

// 正式包的发布回执、附件名和平台布局归SDK；App只消费，不执行SDK源码中的旧脚本。
export async function prepareSDK({root,work,environment=process.env,execute=execFileSync}) {
 if(environment.GITHUB_ACTIONS!=='true')return prepareLocalSDK({root,work,environment,execute});
 const resolution=await resolveSDK({root,pubspec:readFileSync(join(root,'pubspec.yaml'),'utf8'),environment,execute});
 const {name,repository,selected:{release,proof}}=resolution;
 const download=join(work,'downloads'),output=join(work,'packages',name);
 mkdirSync(download,{recursive:true});mkdirSync(dirname(output),{recursive:true});
 if(existsSync(output))throw Error('SDK本轮输出已存在');
 const archives=(proof.assets??[]).filter(asset=>typeof asset?.name==='string'&&/^[A-Za-z0-9_.-]+\.zip$/u.test(asset.name));
 if(archives.length!==1)throw Error('SDK发布回执必须声明唯一ZIP附件');
 const archive=archives[0],stem=archive.name.slice(0,-4);
 const run=(command,args,capture=false)=>{
  const env={...environment};if(command!=='gh'){delete env.GH_TOKEN;delete env.GITHUB_TOKEN;}
  return execute(command,args,{cwd:root,env:command==='gh'?githubEnvironment(env):env,encoding:'utf8',maxBuffer:32*1024*1024,stdio:capture?['ignore','pipe','inherit']:'inherit'});
 };
 for(const filename of [archive.name,stem+'.json',stem+'.sha256']){
  run('gh',releaseDownloadArgs({tag:release.tag_name,repo:repository,assets:release.assets,name:filename,output:join(download,filename),uploaded:true}));
 }
 const metadata=JSON.parse(readFileSync(join(download,stem+'.json'),'utf8'));
 for(const key of ['product_id','platform','software_version','git_commit_sha','producer_run_id','producer_run_attempt']){
  if(metadata[key]!==proof[key])throw Error('SDK附件回执与正式Release不一致：'+key);
 }
 const data=readFileSync(join(download,archive.name)),digest=createHash('sha256').update(data).digest('hex');
 const sums=readFileSync(join(download,stem+'.sha256'),'utf8').trim().split(/\r?\n/u).map(line=>/^([a-f0-9]{64})\s+\*?(.+)$/u.exec(line));
 const recorded=sums.filter(row=>row?.[2]===archive.name);
 if(digest!==archive.sha256||recorded.length!==1||recorded[0][1]!==digest||metadata.assets?.filter(asset=>asset.name===archive.name&&asset.sha256===digest).length!==1)throw Error('SDK正式附件摘要不一致');
 const path=join(download,archive.name),entries=run('/usr/bin/unzip',['-Z1',path],true).trimEnd().split('\n');
 const names=entries.map(value=>value.replace(/\/$/u,''));
 if(!names.length||new Set(names).size!==names.length||names.some(value=>!value||value.includes('\\')||value.includes('\0')||value.startsWith('/')||/^[A-Za-z]:/u.test(value)||value.split('/').some(part=>part==='..'||part==='.'||part==='')))throw Error('SDK ZIP路径无效或重复');
 if(/^l[rwxstST-]{9}\s/mu.test(run('/usr/bin/unzip',['-Z','-l',path],true)))throw Error('SDK ZIP不能包含符号链接');
 run('/usr/bin/unzip',['-q',path,'-d',output]);
 const required=proof.platform==='android'
  ?['maven/org/citizen/sdk/citizensdk/'+proof.software_version+'/citizensdk-'+proof.software_version+'.aar','maven/org/citizen/sdk/citizensdk/'+proof.software_version+'/citizensdk-'+proof.software_version+'.pom']
  :['CitizenSDK.xcframework/Info.plist'];
 for(const relative of required)if(!existsSync(join(output,relative))||!statSync(join(output,relative)).isFile()||statSync(join(output,relative)).size===0)throw Error('SDK正式平台组件缺失：'+relative);
 writeFileSync(join(work,'sdk-sources.json'),JSON.stringify({[name]:{source:'release',software_version:proof.software_version,
  git_commit_sha:proof.git_commit_sha,release_id:release.id,tag_name:release.tag_name,
  producer_run_id:proof.producer_run_id,producer_run_attempt:proof.producer_run_attempt,assets:proof.assets}}));
 console.log('SDK正式Release：'+release.tag_name+'；源码 '+proof.git_commit_sha);
 return {...resolution,output};
}

export async function verifyAndroidRuntime(apk, environment, execute = run) {
    if (!environment.ANDROID_HOME) throw Error('Android SDK工具根目录未提供');
    const analyzer = join(environment.ANDROID_HOME, 'cmdline-tools/latest/bin/apkanalyzer');
    const code = await execute(analyzer, ['dex', 'code', '--class', 'kotlin.Unit', apk],
        dirname(apk), true, environment, 'Android JNI产物核验');
    if (!/^\.class[^\n]* Lkotlin\/Unit;$/m.test(code) ||
        !/^\.field[^\n]*\bstatic\b[^\n]* INSTANCE:Lkotlin\/Unit;$/m.test(code)) {
        throw Error('Release APK缺少JNI需要的kotlin.Unit.INSTANCE');
    }
}

const prefix=platform=>'公民·'+(platform==='ios'?'iOS':'Android')+'·v';
const number=value=>Number.isSafeInteger(value)&&value>0;
const gh=(environment,args)=>execFileSync('gh',args,{env:environment,encoding:'utf8',maxBuffer:16*1024*1024});
const repository=(environment,path)=>'repos/'+environment.GITHUB_REPOSITORY+'/'+path;
const pages=(environment,path,key)=>JSON.parse(gh(environment,['api','--paginate','--slurp',repository(environment,path)]))
    .flatMap(page=>key?page[key]:page);
const remove=(environment,path)=>gh(environment,['api','--method','DELETE',repository(environment,path)]);
const tagPath=tag=>'git/ref/tags/'+encodeURIComponent(tag);
const isCommit=(tag,sha)=>tag.object?.type==='commit'&&tag.object.sha===sha;

export async function cleanup(platform,environment) {
    const current=Number(environment.GITHUB_RUN_ID), platformPrefix=prefix(platform);
    const gone=async path=>{
        // GitHub 删除附件后可能延迟返回404，最多回读十次确认删除结果。 / After GitHub deletes the attachment, it may be delayed to return 404, and read back up to ten times to confirm the deletion result.
        for(let attempt=0;attempt<10;attempt++){
            const result=spawnSync('gh',['api','--method','GET','--include','--silent',repository(environment,path)],
                {env:environment,encoding:'utf8',maxBuffer:16*1024*1024});
            const headers=[result.stdout,result.stderr].filter(Boolean).join('\n');
            const status=[...headers.matchAll(/^HTTP\/[0-9.]+[ \t]+([0-9]{3})(?:[ \t\r]|$)/gm)].at(-1)?.[1];
            if(result.status>0 && status==='404')return;
            check(result.status===0 && status==='200' && attempt<9,'无法确认对象已删除：'+path+'（HTTP '+(status||'unknown')+'）');
            await new Promise(resolve=>setTimeout(resolve,1000));
        }
    };
    const list=(path,key)=>pages(environment,path,key);
    const runs=list('actions/workflows/'+platform+'.yml/runs?branch=main&per_page=100','workflow_runs');
    const keep=new Set([current,...runs.filter(run=>run.status!=='completed').map(run=>run.id)]);
    const latest=new Map();
    for(const run of runs.filter(run=>run.status==='completed'||run.id===current)){
        const result=run.id===current?environment.RESULT:run.conclusion==='success'?'success':'failure';
        const previous=latest.get(result);
        if(!previous || run.run_number>previous.run_number || (run.run_number===previous.run_number && run.id>previous.id)) latest.set(result,run);
    }
    for(const run of latest.values()) keep.add(run.id);
    const releases=()=>list('releases?per_page=100').filter(item=>item.tag_name.startsWith(platformPrefix));
    const deliveries=[];
    for(const item of releases()){
        const proof=JSON.parse(item.body);
        check(proof.product_id==='citizenapp' && proof.platform===platform && number(proof.run_id)
            && number(proof.run_attempt) && /^[a-f0-9]{40}$/u.test(proof.source_sha)
            && /^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$/u.test(proof.version)
            && item.tag_name===platformPrefix+proof.version && item.target_commitish===proof.source_sha,'历史Release回执归属不符');
        const run=runs.find(run=>run.id===proof.run_id);
        if(run)check(run.head_sha===proof.source_sha&&run.run_attempt>=proof.run_attempt,'历史Run来源不符');
        else await gone('actions/runs/'+proof.run_id);
        deliveries.push({item,proof,run});
    }
    const latestDelivery=deliveries.filter(({item,proof,run})=>
        item.draft===false&&item.prerelease===false&&item.published_at&&
        (proof.run_id===current?environment.RESULT==='success':!run||run.conclusion==='success'))
      .sort((a,b)=>String(b.item.published_at).localeCompare(String(a.item.published_at))||b.item.id-a.item.id)[0];
    const preserved=new Set(latestDelivery?[latestDelivery.item.id]:[]);
    for(const {item,proof,run} of deliveries){
        if(run&&run.id!==current&&run.status!=='completed')preserved.add(item.id);
        if(preserved.has(item.id))continue;
        const tag=tagPath(item.tag_name);
        let ref;
        try {ref=api(environment,tag,environment.GITHUB_REPOSITORY);} catch {await gone(tag);}
        if(ref){
            check(isCommit(ref,proof.source_sha),'历史Tag归属不符');
            remove(environment,tag.replace('git/ref/','git/refs/'));
            await gone(tag);
        }
        remove(environment,'releases/'+item.id);
        await gone('releases/'+item.id);
    }
    const caches=()=>list('actions/caches?per_page=100','actions_caches');
    const stale=new Set(caches().filter(cache=>cache.ref==='refs/heads/main' && cache.key.startsWith('citizenapp-'+platform+'-'))
        .flatMap(cache=>{
            const owner=/-([1-9]\d*)-[1-9]\d*$/u.exec(cache.key);
            return owner && !keep.has(Number(owner[1])) ? [cache.id] : [];
        }));
    for(const id of stale) remove(environment,'actions/caches/'+id);
    check(caches().every(cache=>!stale.has(cache.id)),'旧缓存未清理');
    const obsolete=new Set(runs.filter(run=>run.status==='completed' && !keep.has(run.id)).map(run=>run.id));
    for(const id of obsolete){
        // 以 Run 专属列表记录附件归属，避免删除后仓库列表中的 workflow_run 为空。 / Record the attachment attribution with the Run exclusive list, and avoid the workflow_run in the repository list after deletion is empty.
        const attachments=list('actions/runs/'+id+'/artifacts?per_page=100','artifacts').map(artifact=>artifact.id);
        check(attachments.every(number),'旧附件编号无效');
        gh(environment,['run','delete',String(id),'--repo',environment.GITHUB_REPOSITORY]);
        await gone('actions/runs/'+id);
        await gone('actions/runs/'+id+'/logs');
        for(const attachment of attachments) await gone('actions/artifacts/'+attachment);
    }
    check(list('actions/artifacts?per_page=100','artifacts').every(artifact=>!obsolete.has(artifact.workflow_run?.id)),'旧附件未清理');
    // 无回执的孤立Tag不从Run显示名猜归属。 / The isolated Tag without receipt does not show the name guessing from Run.
    const protectedTags=new Set(releases().map(item=>{
        check(preserved.has(item.id),'仍有未清理的Release');
        return item.tag_name;
    }));
    check(list('git/matching-refs/tags/'+encodeURIComponent(platformPrefix)+'?per_page=100')
        .every(tag=>protectedTags.has(tag.ref.replace(/^refs\/tags\//u,''))),'存在无回执的Tag');
    console.log('本平台历史清理完成，保留Run：'+JSON.stringify([...keep].sort((a,b)=>a-b)));
}

export async function build(platform, options={}) {
    if (!['ios','android'].includes(platform)) throw Error('未知公民编译平台');
    const environment=options.environment||process.env;
    const work = options.work || environment.WORK ||
        join(root, 'target/build', `${environment.GITHUB_RUN_ID}-${environment.GITHUB_RUN_ATTEMPT}`);
    const project = join(work, 'project');
    const activeMarker = join(work, 'build-active.json');
    if (existsSync(activeMarker)) throw Error('本轮编译现场仍被占用');
    writeFileSync(activeMarker, JSON.stringify({pid: process.pid}), {flag: 'wx', mode: 0o600});
    let preserve=false;
    try {
        const flutter = join(environment.FLUTTER_ROOT, 'bin/flutter');
        // 本机由Flutter读取工程pubspec版本；只有塔塔自动化覆盖正式版号及构建号。 / This machine reads the project pubspec version by Flutter; only Tata Automation covers the official version number and construction number.
        const version = options.local ? [] : ['--build-name', environment.CITIZENAPP_VERSION,
            '--build-number', environment.GITHUB_RUN_NUMBER];
        const output = join(work, 'artifact');
        if (!options.local) mkdirSync(output);
        const title = `公民·${platform === 'ios' ? 'iOS' : 'Android'}·v${environment.CITIZENAPP_VERSION}`;
        if (platform === 'android') {
            for (const [format, source] of (options.local?[['apk','flutter-apk/app-release.apk']]:[['apk', 'flutter-apk/app-release.apk'], ['appbundle', 'bundle/release/app-release.aab']])) {
                await run(flutter, ['build', format, '--release', '--target-platform', 'android-arm64', ...version], project,false,environment);
                const artifact = join(project, 'build/app/outputs', source);
                if (format === 'apk') await verifyAndroidRuntime(artifact, environment);
                if (options.local) return artifact;
                copyFileSync(artifact, join(output, `${title}.${format === 'apk' ? 'apk' : 'aab'}`));
            }
        } else if(options.local){
            await run(flutter,['build','ios','--release','--no-codesign',...version],project,false,environment);
            return join(project,'build/ios/iphoneos/Runner.app');
        } else {
            await run(flutter, ['build', 'ipa', '--release', '--export-options-plist', join(work, 'signing/export.plist'), ...version], project,false,environment);
            const directory = join(project, 'build/ios/ipa');
            const files = readdirSync(directory).filter(name => name.endsWith('.ipa'));
            if(files.length!==1)throw Error('本轮应有且只有一个正式 IPA');
            copyFileSync(join(directory, files[0]), join(output, `${title}.ipa`));
        }
    } catch(error) {
        preserve=error.keepWork===true;
        throw error;
    } finally {
        // 成败不决定现场占用；只有编译进程组全部退出后才释放标记。 / Success or failure does not determine the occupation of workspace; the mark will only be released after all the compilation process groups exit.
        if (!preserve) {
            try {
                if (platform === 'android') {
                    rmSync(join(project, 'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java'), {force: true});
                }
            } finally {
                rmSync(activeMarker);
            }
        }
    }
}

export function appleSigning(app, entitlements = null) {
 const targets=[];
 const visit=directory=>{for(const name of readdirSync(directory).sort()){
  const file=join(directory,name),info=lstatSync(file);
  if(info.isSymbolicLink())continue;
  if(info.isDirectory())visit(file);
  if(name.endsWith('.framework')||name.endsWith('.dylib')||name.endsWith('.appex'))targets.push({path:relative(app,file).split(sep).join('/'),entitlements:null});
 }};
 visit(app);return [...targets,{path:'.',entitlements}];
}

export function prepareGradle(work,environment,{copy=cpSync,homes}={}){
 const version='9.1.0',distribution='gradle-'+version+'-bin',home=join(work,'gradle');
 const donors=(homes||[environment.GRADLE_USER_HOME,join(root,'target/cache/gradle'),
  join(dirname(environment.FLUTTER_ROOT),'gradle'),join(environment.HOME,'.gradle')]).filter(Boolean);
 let source;
 for(const donor of [...new Set(donors)]){
  const parent=join(donor,'wrapper/dists',distribution);
  try{for(const hash of readdirSync(parent)){
   const candidate=join(parent,hash);
   if(existsSync(join(candidate,'gradle-'+version,'bin/gradle'))&&existsSync(join(candidate,distribution+'.zip.ok'))){source={donor,candidate,hash};break;}
  }}catch{} // 旧缓存不可读不能阻止查找其它已安装工具。 / The old cache is unreadable and cannot prevent the search for other installed tools.
  if(source)break;
 }
 if(!source)throw Error('本机缺少已安装的Gradle '+version+'官方工具；未下载工具');
 const destination=join(home,'wrapper/dists',distribution,source.hash);
 mkdirSync(destination,{recursive:true});
 // 官方发行工具是资源；只复制其安装目录和Wrapper完成标记，不复制锁或执行状态。 / The official distribution tool is a resource; only copy its installation directory and Wrapper completion mark, do not copy the lock or execution status.
 const tool=join(destination,'gradle-'+version);
 cpSync(join(source.candidate,'gradle-'+version),tool,{recursive:true});
 copyFileSync(join(source.candidate,distribution+'.zip.ok'),join(destination,distribution+'.zip.ok'));
 for(const donor of [...new Set([source.donor,...donors])]){
  const dependencies=join(donor,'caches/modules-2'),stage=join(home,'dependencies');
  if(!existsSync(dependencies))continue;
  try{
   copy(dependencies,stage,{recursive:true,filter:path=>!/(?:\.lock|\.lck)$/.test(path)&&!path.endsWith('/gc.properties')});
   mkdirSync(join(home,'caches'),{recursive:true});renameSync(stage,join(home,'caches/modules-2'));break;
  }catch{
   // 依赖下载缓存仅加速：失败后交给原Gradle解析，不以缓存状态判定编译失败。 / Relying on the download cache only to accelerate: after failure, it is handed over to the original Gradle for analysis, and the compilation failure is not determined by the cache state.
   try{rmSync(stage,{recursive:true,force:true});}catch{}
  }
 }
 writeFileSync(join(home,'gradle.properties'),'org.gradle.daemon=false\norg.gradle.caching=false\norg.gradle.configuration-cache=false\nkotlin.compiler.execution.strategy=in-process\n');
 environment.GRADLE_USER_HOME=home;environment.GRADLE_HOME=tool;
 environment.GRADLE_OPTS=(environment.GRADLE_OPTS||'')+' -Dorg.gradle.daemon=false -Dorg.gradle.caching=false -Dorg.gradle.configuration-cache=false';
 delete environment.GRADLE_RO_DEP_CACHE;
 return home;
}

export function releaseDownloadArgs({tag,repo,assets,name,output,uploaded=false}) {
    const matches=(assets??[]).filter(asset=>asset.name===name && (!uploaded || asset.state==='uploaded'));
    check(matches.length===1,'正式Release附件缺失或重复：'+name);
    return ['release','download',tag,'--repo',repo,'--pattern',matches[0].name,'--output',output];
}

const flutterSource = 'https://github.com/flutter/flutter.git';
const flutterVersion = '3.47.2';
const flutterRevision = 'd3b14c876900e553bc736ca19295fc09e3853e8e';

function flutterPaths(environment, cache) {
 return [
  environment.FLUTTER_ROOT, cache, join(root,'target/cache/flutter'),
  ...(environment.PATH || '').split(':').filter(Boolean).map(path => resolve(path, '..')),
  ...readdirSync(dirname(root), {withFileTypes:true})
   .filter(entry => entry.isDirectory() && join(dirname(root), entry.name) !== resolve(root))
   .map(entry => join(dirname(root), entry.name, 'target/cache/flutter')),
 ].filter(Boolean);
}

function writableFlutterCache(tool) {
 try {
  accessSync(join(tool,'bin/cache'),constants.W_OK);
  return true;
 } catch (error) {
  if (['ENOENT','EACCES','EROFS','EPERM'].includes(error.code)) return false;
  throw error;
 }
}

// 本机与塔塔自动化共用同一官方工具准备入口。完整的同版工具直接复用。 / This machine shares the same official tool preparation entrance with Tata Automation. The complete same version of the tool can be reused directly.
export async function prepareFlutter(platform, environment = process.env, {
 cache = join(root, 'target/cache/flutter'), candidates, execute = run,
} = {}) {
 if (!['ios','android'].includes(platform)) throw Error('未知Flutter准备平台');
 const tools = {...environment, GIT_ALLOW_PROTOCOL:'https', FLUTTER_SUPPRESS_ANALYTICS:'true'};
 delete tools.FLUTTER_STORAGE_BASE_URL;
 delete tools.PUB_HOSTED_URL;
 const git = (args, cwd) => execute(environment.GITHUB_ACTIONS==='true'?'git':'/usr/bin/git', args, cwd, true, tools, 'Flutter源码准备');
 const pinned = async tool => (await git(['rev-parse','HEAD'], tool)).trim() === flutterRevision;
 let source;
 for (const candidate of new Set(candidates ?? flutterPaths(environment, cache))) {
  const command = join(candidate, 'bin/flutter');
  if (!existsSync(command)) continue;
  const tool = dirname(dirname(realpathSync(command)));
  if (!existsSync(join(tool, '.git')) || !await pinned(tool)) continue;
  if (!source || tool === cache) source = tool;
 }
 const prepare = async tool => {
  // 已安装工具直接交官方命令，不让自建缓存锁阻塞工具执行。 / The installed tool is directly submitted to the official command, and the self-built cache lock blocking tool is not allowed to be executed.
  await execute(join(tool,'bin/flutter'), ['--no-version-check','precache','--'+platform],
   tool, false, tools, 'Flutter平台引擎准备');
 };
 if (source && writableFlutterCache(source)) {await prepare(source);return source;}
 const parent = dirname(cache);
 mkdirSync(parent, {recursive:true});
 const lock = cache + '.lock';
 mkdirSync(lock);
 let stage, preserve = false;
 try {
  stage = mkdtempSync(join(parent,'flutter-'));
  const tool = join(stage,'sdk');
  if (source) {
   await execute('/bin/cp',['-R',source,tool],stage,false,tools,'复用Flutter源码和缓存');
   await execute('/bin/chmod',['-R','u+w',tool],stage,false,tools,'准备Flutter缓存权限');
  } else {
   await git(['clone','--branch',flutterVersion,'--depth','1',flutterSource,tool],stage);
  }
  if (!await pinned(tool)) throw Error('Flutter ' + flutterVersion + ' 官方提交不匹配');
  await prepare(tool);
  const previous = join(stage,'previous');
  if (existsSync(cache)) renameSync(cache,previous);
  try {
   renameSync(tool,cache);
  } catch (error) {
   if (existsSync(previous)) {
    preserve = true;
    renameSync(previous,cache);
    preserve = false;
   }
   throw error;
  }
  return cache;
 } finally {
  if (!preserve) {
   if (stage) rmSync(stage,{recursive:true,force:true});
   rmSync(lock,{recursive:true});
  }
 }
}

export async function buildMls({project,work,platform,environment=process.env,execute=run}) {
 const manifest=join(project,'chat/mls/Cargo.toml');
 const target=environment.CARGO_TARGET_DIR||join(root,'target/cache/rust');
 const base={...environment,RUSTUP_TOOLCHAIN:'1.97.1',CARGO_TARGET_DIR:target};
 const args=['build','--manifest-path',manifest,'--locked','--release'];
 const own=join(work,'mls');mkdirSync(own,{recursive:true});
 if(platform==='host'){
  const triple='aarch64-apple-darwin', output=join(own,'host/libmls.dylib');
  await execute('cargo',[...args,'--target',triple],project,false,{...base,
   CARGO_TARGET_AARCH64_APPLE_DARWIN_RUSTFLAGS:'-C strip=none -C link-arg=-Wl,-install_name,@rpath/libmls.dylib'},'OpenMLS宿主编译');
  mkdirSync(dirname(output),{recursive:true});
  copyFileSync(join(target,triple,'release/libmls.dylib'),output);
  return output;
 }
 if(platform==='android'){
  if(!environment.ANDROID_HOME)throw Error('OpenMLS Android编译缺少ANDROID_HOME');
  const ndk=join(environment.ANDROID_HOME,'ndk','28.2.13676358','toolchains/llvm/prebuilt',globalThis.process.platform==='darwin'?'darwin-x86_64':'linux-x86_64','bin');
  const clang=join(ndk,'aarch64-linux-android24-clang');
  await execute('cargo',[...args,'--target','aarch64-linux-android'],project,false,{...base,
   CC_aarch64_linux_android:clang,AR_aarch64_linux_android:join(ndk,'llvm-ar'),
   CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER:clang,
   CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS:'-C link-arg=-Wl,-z,max-page-size=16384'},'OpenMLS Android编译');
  const destination=join(project,'android/app/src/main/jniLibs/arm64-v8a');mkdirSync(destination,{recursive:true});
  copyFileSync(join(target,'aarch64-linux-android/release/libmls.so'),join(destination,'libmls.so'));
  const component=join(own,'android/arm64-v8a');mkdirSync(component,{recursive:true});copyFileSync(join(destination,'libmls.so'),join(component,'libmls.so'));
 }
 if(platform==='ios'){
  const slices=[];
  for(const [triple,sdk]of [['aarch64-apple-ios','iphoneos'],['aarch64-apple-ios-sim','iphonesimulator']]){
   const sdkPath=execFileSync('/usr/bin/xcrun',['--sdk',sdk,'--show-sdk-path'],{encoding:'utf8'}).trim();
   const key='CARGO_TARGET_'+triple.toUpperCase().replaceAll('-','_')+'_RUSTFLAGS';
   await execute('cargo',[...args,'--target',triple],project,false,{...base,IPHONEOS_DEPLOYMENT_TARGET:'16.0',
    [key]:'-C strip=none -C link-arg=-isysroot -C link-arg='+sdkPath+' -C link-arg=-Wl,-install_name,@rpath/MLS.framework/MLS'},'OpenMLS iOS编译');
   await verifyMls(join(target,triple,'release/libmls.dylib'),sdk==='iphoneos'?'ios':'ios-simulator');
   const framework=join(own,triple,'MLS.framework');mkdirSync(join(framework,'Headers'),{recursive:true});mkdirSync(join(framework,'Modules'),{recursive:true});
   copyFileSync(join(target,triple,'release/libmls.dylib'),join(framework,'MLS'));
   copyFileSync(join(project,'chat/mls/mls.h'),join(framework,'Headers/mls.h'));
   writeFileSync(join(framework,'Modules/module.modulemap'),'framework module MLS {\n umbrella header "mls.h"\n export *\n}\n');
   writeFileSync(join(framework,'Info.plist'),'<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>MLS</string><key>CFBundleIdentifier</key><string>com.crcfrcn.citizenapp.chat.mls</string><key>CFBundleName</key><string>MLS</string><key>CFBundlePackageType</key><string>FMWK</string><key>CFBundleShortVersionString</key><string>1.0.0</string><key>CFBundleVersion</key><string>1</string><key>MinimumOSVersion</key><string>16.0</string></dict></plist>');
   slices.push('-framework',framework);
  }
  const framework=join(project,'ios/Frameworks/MLS.xcframework');mkdirSync(dirname(framework),{recursive:true});
  rmSync(framework,{recursive:true,force:true});
  await execute('/usr/bin/xcodebuild',['-create-xcframework',...slices,'-output',framework],project,false,base,'OpenMLS iOS装配');
 }
}

export async function verifyMls(file,platform){
 if(!lstatSync(file).isFile())throw Error('OpenMLS产物缺失');
 const nm=platform==='android'?join(process.env.ANDROID_HOME||join(process.env.HOME,'Library/Android/sdk'),'ndk/28.2.13676358/toolchains/llvm/prebuilt',process.platform==='darwin'?'darwin-x86_64':'linux-x86_64','bin/llvm-nm'):'/usr/bin/nm';
 const symbols=execFileSync(nm,platform==='android'?['-D','--defined-only',file]:['-g',file],{encoding:'utf8'});
 const header=readFileSync(join(root,'chat/mls/mls.h'),'utf8');
 const expected=[...header.matchAll(/\b(mls_[a-z_]+)\s*\(/gu)].map(m=>m[1]);
 if(expected.length!==10)throw Error('OpenMLS公开头的符号集合不完整');
 for(const name of expected){
  if(!new RegExp('(?:^|\\s)_?'+name+'(?:\\s|$)','u').test(symbols))throw Error('OpenMLS缺少FFI符号：'+name);
 }
 if(platform!=='android'){
  const commands=execFileSync('/usr/bin/xcrun',['otool','-l',file],{encoding:'utf8'});
  const offset=/cmd LC_SYMTAB[\s\S]*?\bstroff\s+(\d+)/u.exec(commands)?.[1];
  if(!offset||BigInt(offset)%8n!==0n)throw Error('OpenMLS Mach-O字符串表未按8字节对齐');
 }

}

// 为明确的第一方生成输出写入职责简介；保留工具指令、许可和全部生成代码。 / Write the description of the responsibility for a clear first-party generation output; keep the tool instructions, licenses and all generated code.

export function stageAppSource(root,project,platform,execute=execFileSync){
 const opposite=platform==='ios'?'android':'ios';
 const paths=execute('git',['ls-tree','--name-only','-z','HEAD'],{cwd:root,encoding:'utf8'}).split('\0').filter(name=>name&&name!==opposite);
 if(!paths.includes('pubspec.yaml'))throw Error('App提交缺少pubspec.yaml');
 const archive=execute('git',['archive','HEAD','--',...paths],{cwd:root,maxBuffer:128*1024*1024});
 execute('tar',['-xf','-','-C',project],{input:archive});
}

export async function prepareBundledResources(project,{environment=process.env,execute=run,patchWallet=prepareWallet}={}){
 // 同名打包只覆盖本轮装配的脚本副本。 / In-place bundling only replaces the staged script.
 if(resolve(project)===root)throw Error('付款脚本只能在本轮装配工程中生成');
 const assets=join(project,'topup/web');
 const tools={...environment,npm_config_ignore_scripts:'true',
  ...(environment.GITHUB_ACTIONS==='true'?{}:{npm_config_cache:environment.npm_config_cache??environment.NPM_CONFIG_CACHE??join(root,'target/cache/npm')})};
 await execute('npm',['ci','--prefer-offline','--ignore-scripts','--no-audit','--no-fund'],assets,false,tools,'App资源准备');
 patchWallet(assets);
 await execute(tools.ESBUILD_BIN||'esbuild',['metamask.js','--bundle','--format=iife','--global-name=CitizenTopup','--platform=browser',
  '--target=safari15,chrome100','--minify','--allow-overwrite','--outfile=metamask.js','--define:process.env.NODE_ENV="production"'],assets,false,tools,'App资源准备');
}

// 原生资源读取App自己的主题值，不保存另一份色号。 / Native resources read the App theme instead of storing a second colour.
export function appThemeColor(source=root){
 const value=/static const Color primary\s*=\s*Color\(0xFF([0-9a-f]{6})\)/iu.exec(readFileSync(join(source,'system/lib/theme.dart'),'utf8'))?.[1];
 if(!value)throw Error('App主题必须声明唯一不透明主色');
 return '#'+value.toUpperCase();
}

// 本地编译和自动化共用官方Flutter语言生成入口，仅写普通工程。 / Local builds and automation use the same official Flutter generator in an ordinary project.
export async function prepareLanguages(project,{source=root,environment=process.env,execute=run}={}){
 const path=realpathSync(project);
 if(path===realpathSync(root)||path===realpathSync(source))throw Error('语言生成禁止写正式源码');
 const declared=/^  language:\n    path: ([^\n]+)/mu.exec(readFileSync(join(source,'pubspec.yaml'),'utf8'))?.[1];
 if(!declared)throw Error('App未声明language共享包');
 const owner=environment.CITIZENCHAIN_ROOT?join(environment.CITIZENCHAIN_ROOT,'crates/language'):resolve(source,declared);
 const descriptor=JSON.parse(readFileSync(join(owner,'package.json'),'utf8'));
 if(descriptor.name!=='language'||typeof descriptor.exports?.['./prepare']!=='string')throw Error('language公开装配声明无效');
 const {prepareLanguage}=await import(pathToFileURL(resolve(owner,descriptor.exports['./prepare'])).href);
 const output=join(path,'language');
 await prepareLanguage({source:owner,output,flutterRoot:environment.FLUTTER_ROOT,environment,
  execute:async(command,args,cwd,env)=>execute(command,args,cwd,false,env,'共用语言装配')});
 for(const directory of [path,...readdirSync(path).map(name=>join(path,name)).filter(directory=>existsSync(join(directory,'pubspec.yaml')))]){
  const file=join(directory,'pubspec.yaml');
  if(!existsSync(file))continue;
  const text=readFileSync(file,'utf8');
  if(/^  language:\n    path:/mu.test(text))writeFileSync(file,text.replace(/(^  language:\n    path:) [^\n]+/mu,'$1 '+relative(directory,output).replaceAll('\\','/')));
 }
 return output;
}

export function verifyAppIcons(project,{source=root,flutterRoot}){
 execFileSync(join(flutterRoot,'bin/cache/dart-sdk/bin/dart'),['--packages='+join(project,'.dart_tool/package_config.json'),join(source,'assets/generate.dart'),'--color',appThemeColor(source),'--check'],{cwd:project,stdio:'inherit'});
}

// 双端原生启动层读取同一张完整启动图，Android 系统过渡只配置同色底。
export function prepareNativeLaunchScreen(native,platform,logo){
 const artwork=join(logo,'launch480.png');
 if(platform==='android'){
  const res=join(native,'app/src/main/res');
  const put=(file,contents)=>{
   const output=join(res,file);
   mkdirSync(dirname(output),{recursive:true});
   writeFileSync(output,contents);
  };
  const background='<layer-list xmlns:android="http://schemas.android.com/apk/res/android"><item android:drawable="@android:color/white"/></layer-list>';
  for(const folder of ['drawable','drawable-v21'])put(folder+'/launch_background.xml',background);
  put('drawable/launch_clear_icon.xml','<vector xmlns:android="http://schemas.android.com/apk/res/android" android:width="1dp" android:height="1dp" android:viewportWidth="1" android:viewportHeight="1"><path android:fillColor="#00000000" android:pathData="M0,0h1v1h-1z"/></vector>');
  for(const folder of ['values-v31','values-night-v31']){
   put(folder+'/styles.xml','<resources><style name="LaunchTheme" parent="@android:style/Theme.Light.NoTitleBar"><item name="android:windowSplashScreenBackground">@android:color/white</item><item name="android:windowSplashScreenAnimatedIcon">@drawable/launch_clear_icon</item></style></resources>');
  }
  const output=join(res,'drawable-nodpi','launch_artwork.png');
  mkdirSync(dirname(output),{recursive:true});
  copyFileSync(artwork,output);
  return;
 }
 const storyboard=join(native,'Runner/Base.lproj/LaunchScreen.storyboard');
 const source=readFileSync(storyboard,'utf8');
 const image=source.match(/<imageView\b[^>]*\bimage="LaunchImage"[^>]*>/)?.[0];
 const imageId=image?.match(/\bid="([^"]+)"/)?.[1];
 const view=source.match(/<view\b[^>]*\bkey="view"[^>]*\bid="([^"]+)"/)?.[1];
 if(!imageId||!view||!source.includes('<constraints>')){
  throw Error('启动 storyboard 缺少图片或布局锚点');
 }
 // 系统与运行时共用同一个生成的启动页，以布局和图片区分旧缓存。
 const launchRevision=createHash('sha256').update(source).update(readFileSync(artwork)).digest('hex').slice(0,12);
 const launchName='CitizenLaunchScreen'+launchRevision;
 const launchLogo='CitizenLaunchArtwork'+launchRevision+'.png';
 const plistPath=join(native,'Runner/Info.plist');
 const projectPath=join(native,'Runner.xcodeproj/project.pbxproj');
 const plist=readFileSync(plistPath,'utf8');
 const project=readFileSync(projectPath,'utf8');
 const launchKey=/(<key>UILaunchStoryboardName<\/key>\s*<string>)LaunchScreen(<\/string>)/;
 if(!launchKey.test(plist)||!project.includes('Base.lproj/LaunchScreen.storyboard')||!project.includes('CitizenLaunchArtwork.png')){
  throw Error('iOS 启动 storyboard 未在 Info.plist 和 Xcode 工程中登记');
 }
 const constraints=['top','bottom','leading','trailing'].map(edge=>
  `<constraint firstItem="${imageId}" firstAttribute="${edge}" secondItem="${view}" secondAttribute="${edge}" id="launch-${edge}"/>`).join('\n');
 writeFileSync(join(dirname(storyboard),launchName+'.storyboard'),source
  .replace(image,image.replace('contentMode="center"','contentMode="scaleAspectFit"').replace('image="LaunchImage"','image="'+launchLogo+'"'))
  .replace(/<constraint\b[^>]*\/>/g,entry=>entry.includes('firstItem="'+imageId+'"')?'':entry)
  .replace('<constraints>','<constraints>\n'+constraints)
  .replace(/<image name="LaunchImage" width="\d+" height="\d+"\/>/,'<image name="'+launchLogo+'" width="780" height="1688"/>'));
 writeFileSync(projectPath,project.replaceAll('LaunchScreen.storyboard',launchName+'.storyboard').replaceAll('CitizenLaunchArtwork.png',launchLogo));
 writeFileSync(plistPath,plist.replace(launchKey,'$1'+launchName+'$2'));
 unlinkSync(storyboard);
 rmSync(join(native,'Runner/Assets.xcassets/LaunchImage.imageset'),{recursive:true,force:true});
 copyFileSync(artwork,join(native,'Runner',launchLogo));
}

export function prepareNativeProject(project,platform,{source:root,flutterRoot}){
 const env={FLUTTER_ROOT:flutterRoot};
 const put=(p,s)=>{mkdirSync(dirname(p),{recursive:true});writeFileSync(p,s);};
 const copy=(a,b)=>{mkdirSync(dirname(b),{recursive:true});cpSync(a,b,{recursive:true,verbatimSymlinks:true});};
  const native=join(project,platform),inputs=JSON.parse(readFileSync(join(root,platform,'inputs.json'),'utf8')).files;for(const [name,text]of Object.entries(inputs)){const mapped=platform==='android'?name:name.replace('source/Info.plist','Runner/Info.plist').replace('project/Runner.xcscheme','Runner.xcodeproj/xcshareddata/xcschemes/Runner.xcscheme');put(join(native,mapped),text);}
  const logo=join(root,'assets/logo');
  if(platform==='android')copy(join(root,'system/test/signing_outcome.json'),
    join(native,'app/src/androidTest/assets/signing_outcome.json'));
  if(platform==='android'){const generated=join(native,'app/src/main/kotlin/com/crcfrcn/citizenapp/MainActivity.kt');if(existsSync(generated))unlinkSync(generated);const settings=join(native,'settings.gradle.kts');put(settings,readFileSync(settings,'utf8').replace(/id\("com.android.application"\) version "[^"]+"/,'id("com.android.application") version "9.0.1"').replace(/id\("org.jetbrains.kotlin.android"\) version "[^"]+"/,'id("org.jetbrains.kotlin.android") version "2.2.20"'));const wrapper=join(native,'gradle/wrapper/gradle-wrapper.properties');put(wrapper,readFileSync(wrapper,'utf8').replace(/gradle-[0-9.]+-(?:bin|all)\.zip/,'gradle-9.1.0-bin.zip'));put(join(native,'app/build.gradle.kts'),readFileSync(join(root,'android/app.gradle.kts'),'utf8').replace('    id("org.jetbrains.kotlin.android")','').replace('namespace = "com.crcfrcn.citizenapp"','namespace = "com.crcfrcn.citizenapp"\n    sourceSets.getByName("main").manifest.srcFile("AndroidManifest.xml")'));for(const [src,dst]of [['main.kt','app/MainActivity.kt'],['chat.kt','app/ChatMediaChannel.kt'],['media.kt','square/SquareMediaChannel.kt'],['tests.kt','tests/Tests.kt']])copy(join(root,'android',src),join(native,dst));put(join(native,'app/src/main/res/values/strings.xml'),'<resources><string name="app_name">公民</string></resources>');put(join(native,'app/src/main/res/values-en/strings.xml'),'<resources><string name="app_name">CitizenApp</string></resources>');put(join(native,'app/src/main/res/xml/network_security_config.xml'),'<network-security-config><base-config cleartextTrafficPermitted="false" /></network-security-config>');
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

 if(platform==='ios'){
   const template=join(env.FLUTTER_ROOT,'packages/flutter_tools/templates/cocoapods/Podfile-ios');
   const postInstall=`post_install do |installer|
  File.write(
    File.join(installer.sandbox.root.to_s, 'Target Support Files', 'isar_community_flutter_libs',
      'isar_community_flutter_libs-xcframeworks-output-files.xcfilelist'),
    "\${PODS_XCFRAMEWORKS_BUILD_DIR}/isar_community_flutter_libs/libisar.a\n",
  )
`;
   const podfile=readFileSync(template,'utf8').replace(/^# platform :ios.*$/m,"platform :ios, '16.0'")
    .replace('post_install do |installer|',postInstall);
   put(join(native,'Podfile'),podfile);
 }
}

export async function assembleProject(env,{execFileSync:execute=execFileSync}={}){
 const root=env.GITHUB_WORKSPACE,work=env.WORK,platform=env.PLATFORM;
 const project=join(work,'project'),flutter=join(env.FLUTTER_ROOT,'bin/flutter');
 const run=(cmd,args,cwd=project,extra={},capture=false)=>{
  const environment={...env,...extra};
  if(cmd!=='gh'){delete environment.GH_TOKEN;delete environment.GITHUB_TOKEN;}
  return execute(cmd,args,{cwd,env:environment,encoding:'utf8',maxBuffer:32*1024*1024,
   stdio:capture?['ignore','pipe','inherit']:'inherit'});
 };
 const put=(p,s)=>{mkdirSync(dirname(p),{recursive:true});writeFileSync(p,s);};
 if(!['ios','android'].includes(platform)||realpathSync(work)!==work||!work.startsWith(join(root,'target/build')+sep))throw Error('App Runner现场无效');
 const {name,output:sdk}=await prepareSDK({root,work,environment:env,execute});
 mkdirSync(project);
 run(flutter,['create','--platforms='+platform,'--project-name=citizenapp','--org=com.crcfrcn','--empty','--no-pub','.']);
 stageAppSource(root,project,platform,execute);
 const lock=join(project,'pubspec.lock');
 put(lock,readFileSync(lock,'utf8').replace(/^  citizen_sdk:\n(?: {4}.*\n)*/m,''));
 const chain=join(work,'chain');
 run('git',['clone','--filter=blob:none','--sparse','--depth=1','--branch','main','https://github.com/crcfrcn/citizenchain.git',chain],root);
 run('git',['-C',chain,'sparse-checkout','set','--no-cone','/CitizenChainWhitepaper.md','/assets/icons/','/runtime/genesis/gold/','/crates/language/','/crates/protocol/'],root);
 put(join(work,'chain-source-sha'),run('git',['-C',chain,'rev-parse','HEAD'],root,{},true));
 mapSdkSource(project,name,sdk,{chain});
 appendFileSync(env.GITHUB_ENV,'CITIZENCHAIN_ROOT='+chain+'\nCITIZENSDK_SOURCE_DIR='+sdk+'\n');
 const language=await prepareLanguages(project,{source:root,environment:{...env,CITIZENCHAIN_ROOT:chain},execute:async(cmd,args,cwd,_capture,environment)=>run(cmd,args,cwd,environment)});
 put(lock,readFileSync(lock,'utf8').replace(/^  (?:language|citizen_protocol):\n(?: {4}.*\n)*/gm,''));
 await preparePackages(project,{sources:[language,join(project,'protocol')],environment:env,execute:async(command,args,cwd)=>run(command,args,cwd)});
 verifyAppIcons(project,{source:root,flutterRoot:env.FLUTTER_ROOT});
 prepareNativeProject(project,platform,{source:root,flutterRoot:env.FLUTTER_ROOT});
 await prepareWhitepaper(project,{sourceRoot:root,work,environment:{...env,CITIZENCHAIN_WHITEPAPER_ROOT:chain}});
 await buildMls({project,work,platform,environment:env});
 if(platform==='ios')run('pod',['install','--deployment'],join(project,'ios'));
 await prepareBundledResources(project,{environment:env,execute:async(command,args,cwd,_capture,environment)=>run(command,args,cwd,environment)});
}

export function packageRoots(root){
 const text=readFileSync(join(root,'pubspec.yaml'),'utf8');
 const block=/^workspace:\n((?:  - .*\n)+)/m.exec(text)?.[1];
 if(!block)throw Error('产品workspace声明缺失');
 const members=block.trimEnd().split('\n').map(line=>line.slice(4).trim().replace(/^(['"])(.*)\1$/,'$2'));
 if(new Set(members).size!==members.length||members.some(path=>!path||path.includes('/')||path==='..'))throw Error('workspace包目录无效或重复');
 return [root,...members.map(path=>join(root,path))];
}

// 将本机编译或塔塔自动化取得的原生 SDK 装配到 Flutter 工程。
export function mapSdkSource(project,name,output,{chain=resolve(root,'../citizenchain')}={}){
 if(name!=='citizensdk')throw Error('SDK产品身份不符');
 const receipt=JSON.parse(readFileSync(join(dirname(dirname(output)),'sdk-sources.json'),'utf8'))[name];
 if(!['release','local_workspace'].includes(receipt?.source)||!/^\d+\.\d+\.\d+$/u.test(receipt.software_version))throw Error('SDK版本回执缺失');
 const native=join(project,'native');mkdirSync(native,{recursive:true});
 const maven=join(output,'maven');
 if(existsSync(maven)){
  const artifact=join(maven,'org/citizen/sdk/citizensdk',receipt.software_version,'citizensdk-'+receipt.software_version+'.aar');
  if(!statSync(artifact).isFile()||/[\r\n\\]/u.test(maven))throw Error('SDK Maven输入无效');
  writeFileSync(join(native,'citizensdk.properties'),'repository='+maven+'\nversion='+receipt.software_version+'\n');
 }else{
  const frame=join(output,'CitizenSDK.xcframework');statSync(join(frame,'Info.plist'));
  cpSync(frame,join(project,'ios/Frameworks/CitizenSDK.xcframework'),{recursive:true});
 }
 const protocol=join(chain,'crates/protocol'),declaration=readFileSync(join(protocol,'pubspec.yaml'),'utf8');
 if(!/^name: citizen_protocol$/mu.test(declaration))throw Error('公共审阅包身份不符');
 const prepared=join(project,'protocol');mkdirSync(prepared);writeFileSync(join(prepared,'pubspec.yaml'),declaration);cpSync(join(protocol,'lib'),join(prepared,'lib'),{recursive:true});
 for(const member of packageRoots(project)){
  const file=join(member,'pubspec.yaml'),source=readFileSync(file,'utf8');
  if(/^  citizen_sdk:/mu.test(source))throw Error('App不能继续声明已移除的SDK Dart包');
  writeFileSync(file,source.replace(/(^  citizen_protocol:\n    path:) [^\n]+/mu,'$1 '+relative(member,prepared).replaceAll('\\','/')));
 }
 return {version:receipt.software_version,protocol:prepared};
}

// 仅由官方Pub在普通工程生成本轮SDK及内部包的path锁条目；原第三方记录不变。 / Only the path lock entry of the official Pub in the general engineering cost wheel SDK and internal package; the original third-party record remains unchanged.
// 新包必须由官方Pub配置指向本轮SDK源码，第三方新增、漂移或缺件直接失败。 / The new package must be pointed to the source code of this round of SDK by the official Pub configuration. Third-party addition, drift or missing parts will fail directly.
export async function preparePackages(project,{sources,environment=process.env,execute=run}){
 if(realpathSync(project)===realpathSync(root))throw Error('依赖装配禁止修改正式源码锁');
 const file=join(project,'pubspec.lock');
 const records=text=>new Map([...text.matchAll(/^  ([a-z][a-z0-9_]*):\n((?:    .*\n|\n)+)/gm)]
  .map(([,name,body])=>[name,body.split('\n').filter(line=>line.trim()).join('\n')]));
 const before=records(readFileSync(file,'utf8'));
 if(!before.size)throw Error('依赖装配缺少原锁记录');
 const roots=sources.map(source=>realpathSync(source));
 const flutter=join(environment.FLUTTER_ROOT,'bin/flutter');
 await execute(flutter,['pub','get'],project,false,environment,'依赖装配');
 const after=records(readFileSync(file,'utf8'));
 for(const [name,record]of before)if(after.get(name)!==record)throw Error('依赖装配改变原锁记录：'+name);
 const configFile=join(project,'.dart_tool/package_config.json');
 const packages=JSON.parse(readFileSync(configFile,'utf8')).packages;
 for(const [name,record]of after){
  if(before.has(name))continue;
  const entry=packages.find(entry=>entry.name===name);
  if(!/^    source: path$/m.test(record)||!entry)throw Error('依赖装配新增非本轮公共包：'+name);
  const path=realpathSync(fileURLToPath(new URL(entry.rootUri,pathToFileURL(configFile))));
  if(!roots.some(source=>path===source||path.startsWith(source+sep)))throw Error('依赖装配新增非本轮公共包：'+name);
 }
 await execute(flutter,['pub','get','--enforce-lockfile'],project,false,environment,'依赖锁验收');
}

export function prepareWallet(assets) {
    if (resolve(assets) === resolve(root, 'topup/web')) throw Error('付款补丁只能写入隔离工程');
    const sdk = join(assets, 'node_modules/@metamask/connect-multichain');
    if (JSON.parse(readFileSync(join(sdk, 'package.json'), 'utf8')).version !== '1.2.0') {
        throw Error('付款补丁仅支持锁定Connect 1.2.0');
    }
    const file = join(sdk, 'dist/browser/es/connect-multichain.mjs');
    const source = readFileSync(file, 'utf8');
    const start = '      request(payload, options) {';
    const end = '      onNotification(callback) {';
    const timeout = '              this.rejectRequest(request.id, new TransportTimeoutError());';
    const first = source.indexOf(start), last = source.indexOf(end, first);
    if (first < 0 || last < first || source.indexOf(start, first + start.length) !== -1) {
        throw Error('付款补丁目标不唯一或已变化');
    }
    const method = source.slice(first, last);
    if (method.split(timeout).length !== 2 || method.includes('request.params?.request?.method')) {
        throw Error('付款补丁超时目标不唯一、已变化或已应用');
    }
    const fixed = method.replace(timeout,
        '              // 付款仍可能广播；超时只结束App等待，原回执继续归原请求。\n' +
        '              if (request.method === "wallet_invokeMethod" && request.params?.request?.method === "eth_sendTransaction") return;\n' + timeout);
    writeFileSync(file, source.slice(0, first) + fixed + source.slice(last));
}

export function prepareTests(project){
 const source=join(project,'lib/test'),destination=join(project,'test');
 if(realpathSync(project)===realpathSync(root)||existsSync(destination))throw Error('测试装配只能写尚未生成test的普通工程');
 const visit=directory=>{for(const entry of readdirSync(directory,{withFileTypes:true})){
  const from=join(directory,entry.name);
  if(entry.isDirectory()){visit(from);if(!readdirSync(from).length)rmSync(from,{recursive:true});continue;}
  if(!entry.isFile()||!entry.name.endsWith('.dart'))continue;
  const to=join(destination,relative(source,from));
  const text=readFileSync(from,'utf8').replace(/^((?:import|export|part)\s+)(['"])(\.\.?\/[^'"]+)\2/gm,(_,prefix,quote,uri)=>{
   const target=resolve(dirname(from),uri);
   const mapped=target.startsWith(source+sep)?join(destination,relative(source,target)):target;
   let path=relative(dirname(to),mapped).split(sep).join('/');if(!path.startsWith('.'))path='./'+path;
   return prefix+quote+path+quote;
  });
  mkdirSync(dirname(to),{recursive:true});writeFileSync(to,text);rmSync(from);
 }};
 visit(source);
}

export function testFiles(root,{assembled=false}={}){
 const files=[];
 const walk=path=>{for(const entry of readdirSync(path,{withFileTypes:true})){
  const name=join(path,entry.name);if(entry.isDirectory())walk(name);else if(entry.isFile()&&entry.name.endsWith('_test.dart'))files.push(name);
 }};
 if(!assembled&&existsSync(join(root,'test')))throw Error('产品根目录禁止test目录或文件');
 for(const owner of packageRoots(root)){
  const path=owner===root?join(owner,assembled?'test':'lib/test'):join(owner,'test');if(!existsSync(path))throw Error('包缺少唯一测试目录：'+owner);walk(path);
 }
 return files.sort();
}
const cancellation=new AbortController();
async function run(command,args,cwd,capture=false,environment=process.env,label='测试命令'){
 cancellation.signal.throwIfAborted();
 return await new Promise((done,fail)=>{
  const child=spawn(command,args,{cwd,env:environment,detached:true,stdio:capture?['ignore','pipe','pipe']:'inherit'});
  child.stderr?.resume();
  let output='';if(capture)child.stdout.on('data',bytes=>{output+=bytes;});
  let timer, failure;
  const cancel=()=>{if(timer)return;cancellation.abort();try{process.kill(-child.pid,'SIGTERM');}catch{}
   timer=setTimeout(()=>{try{process.kill(-child.pid,'SIGKILL');}catch{}},30000);
  };
  for(const signal of ['SIGINT','SIGTERM'])process.once(signal,cancel);
  child.once('error',error=>{failure=error;});child.once('close',async code=>{
   for(const signal of ['SIGINT','SIGTERM'])process.removeListener(signal,cancel);
   clearTimeout(timer);
   for(let retry=0;retry<100&&child.pid;retry++){
    try{process.kill(-child.pid,0);}catch(error){if(error.code==='ESRCH')break;}
    try{process.kill(-child.pid,'SIGKILL');}catch{}
    if(retry===99)return fail(Object.assign(Error('测试后代未退出，须保留现场'),{keepWork:true}));
    await new Promise(resolve=>setTimeout(resolve,100));
   }
   code===0&&!cancellation.signal.aborted?done(output):fail(failure||Error(label+'失败或取消：'+command+' '+code));
  });
 });
}
export function verifyReport(file,expected){
 const events=readFileSync(file,'utf8').trim().split('\n').map(JSON.parse);
 const started=events.filter(row=>row.type==='testStart'),starts=new Map(started.map(({test})=>[test.id,test.suiteID]));
 const ended=events.filter(row=>row.type==='testDone'),done=events.filter(row=>row.type==='done');
 const suites=new Map(events.filter(row=>row.type==='suite').map(({suite})=>[suite.id,suite.path&&resolve(suite.path)]));
 const visible=ended.filter(row=>!row.hidden),tested=new Set(visible.map(row=>suites.get(starts.get(row.testID))));
 const paths=new Set(expected.map(path=>resolve(path)));
 if(!starts.size||started.length!==starts.size||new Set(ended.map(row=>row.testID)).size!==ended.length||ended.some(row=>!starts.has(row.testID))||done.length!==1||done[0].success!==true||ended.length!==starts.size||
    ended.some(row=>row.skipped||row.result!=='success')||!paths.size||tested.size!==paths.size||
    [...tested].some(path=>!paths.has(path)))throw Error('Flutter回归失败、跳过或漏跑');
 return {files:expected.length,tests:visible.length};
}
// 参数使用配置的同一闭集；空设备或未知组在任何子进程启动前失败。 / Parameters use the same closed set configured; empty devices or unknown groups fail before any sub-process starts.
export function testPlan(argv,environment=process.env){
 const [suite='host',platform,...options]=argv,inputs={suite};
 if(options.length%2)throw Error('测试参数必须成对');
 for(let i=0;i<options.length;i+=2){
  const key=options[i].replace(/^--/,'');
  if(!options[i].startsWith('--')||Object.hasOwn(inputs,key))throw Error('重复或无效测试参数');
  inputs[key]=options[i+1];
 }
 if(suite==='host'&&platform)throw Error('宿主组不接受平台参数');
 testArguments(platform,inputs);
 const work=environment.WORK;
 if(!work||resolve(work)!==work||!existsSync(work)||!statSync(work).isDirectory())throw Error('测试需要本轮独占绝对WORK目录');
 if(suite==='host')return {suite,work};
 if(suite==='compile'){
  if(inputs.scope&&!['all','ui','unit'].includes(inputs.scope))throw Error('未知编译范围');
  return {suite,platform,work,scope:inputs.scope||'all'};
 }
 if(!inputs.device||!/^[A-Za-z0-9_.:-]+$/.test(inputs.device))throw Error('设备测试必须指定有效隔离设备');
 if(inputs.fixture&&!/^[A-Za-z0-9_-]+\.mp4$/.test(inputs.fixture))throw Error('夹具只能是隔离缓存内的合成视频文件名');
 if(platform==='ios'){
  if(!inputs.artifact||!inputs.artifact.endsWith('.xctestrun')||!existsSync(inputs.artifact))throw Error('须提供已编译xctestrun');
 }else if(!/^[A-Za-z0-9_.]+\/[A-Za-z0-9_.]+$/.test(inputs.component||''))throw Error('须提供已安装测试组件');
 return {suite,platform,work,...inputs,cases:testSuites[platform][suite]};
}

export function verifyAndroidReport(output,expected){
 const starts=new Set(),ended=new Map(),metrics=[];let status={},finished=false;
 for(const line of output.split(/\r?\n/)){
  if(finished&&/^INSTRUMENTATION_/.test(line))throw Error('Android终态后仍有运行器状态');
  const field=/^INSTRUMENTATION_STATUS: ([^=]+)=(.*)$/.exec(line);
  if(field){status[field[1]]=field[2];continue;}
  const code=/^INSTRUMENTATION_STATUS_CODE: (-?\d+)$/.exec(line);
  if(code){
   if(status.citizenapp_metrics)metrics.push(JSON.parse(status.citizenapp_metrics));
   const id=status.class+'#'+status.test,value=Number(code[1]);
   if(value===1){if(starts.has(id))throw Error('Android重复开始');starts.add(id);}
   else if(value!==2){if(!starts.has(id)||ended.has(id)||value!==0)throw Error('Android失败、跳过或无开始');ended.set(id,value);}
   status={};
  }
  if(/^INSTRUMENTATION_CODE:/.test(line)){
   if(line!=='INSTRUMENTATION_CODE: -1'||Object.keys(status).length)throw Error('Android终态无效或状态帧未结束');
   finished=true;
  }
  if(/^INSTRUMENTATION_(FAILED|ABORTED):/.test(line))throw Error('Android运行器失败');
 }
 if(!finished||!expected.length||starts.size!==expected.length||ended.size!==expected.length||expected.some(id=>!ended.has(id)))throw Error('Android零用例或漏跑');
 return {tests:ended.size,metrics};
}
const testID=value=>value.replace(/\(\)$/,'').split('/').slice(-2).join('/');
export function verifyAppleReport(report,expected){
 const cases=[];
 const walk=node=>{if(node.nodeType==='Test Case')cases.push(node);for(const child of node.children||[])walk(child);};
 for(const node of report.testNodes||[])walk(node);
 const ids=cases.map(node=>testID(node.nodeIdentifier||''));
 if(!expected.length||cases.length!==expected.length||new Set(ids).size!==ids.length||cases.some(node=>node.result!=='Passed')||expected.some(id=>!ids.includes(testID(id))))throw Error('iOS失败、跳过、零用例或漏跑');
 return {tests:cases.length};
}
export function verifyMetrics(platform,rows,expected){
 const samples=[];
 for(const id of expected){
  if(platform==='ios'){
   const matches=rows.filter(row=>testID(row.testIdentifier)===testID(id));
   const required=performanceMetrics[testID(id)];
   if(matches.length!==1||!required||!matches[0].testRuns?.length)throw Error('iOS缺少唯一性能场景或测量运行');
   const values=[];
   for(const run of matches[0].testRuns){
    if(!Array.isArray(run.metrics)||!run.metrics.length)throw Error('iOS缺少有效性能测量');
    for(const metric of run.metrics){
     if(!Array.isArray(metric.measurements)||!metric.measurements.length||metric.measurements.some(n=>!Number.isFinite(n)))throw Error('iOS缺少有效性能测量');
    }
    for(const item of required){
     const found=run.metrics.filter(metric=>typeof metric.displayName==='string'&&
      (item.name==='Clock Monotonic Time'?metric.displayName===item.name:metric.displayName.startsWith(item.name)));
     if(found.length!==1||!item.units.includes(found[0].unitOfMeasurement)||found[0].measurements.some(n=>n<=0))throw Error('iOS缺少必需性能指标、单位无效或重复');
    }
    values.push(...run.metrics);
   }
   samples.push({test:id,metrics:values.map(({displayName,unitOfMeasurement,measurements})=>({displayName,unitOfMeasurement,measurements}))});
  }else{
   const values=rows.filter(row=>row.test===id);
   if(values.length!==1||values[0].samples?.length!==5||values[0].samples.some(row=>!Number.isFinite(row.elapsed_ns)||row.elapsed_ns<=0||!Number.isFinite(row.pss_kb)||row.pss_kb<=0))throw Error('Android缺少有效性能测量');
   samples.push(values[0]);
  }
 }
 return {assessment:'unassessed',reason:'除创作者首帧1秒断言外，须由固定设备建立基线',samples};
}

// 设备执行单列；只消费显式预编译产物，不调用构建、签名或安装命令。 / The device executes a single column; only consumes explicit pre-compiled artifacts, and does not call build, signature or installation commands.
export async function deviceTests(plan,execute=run,environment=process.env){
 const {platform,suite,work,cases}=plan;
 if(platform==='android'){
  const args=['-s',plan.device,'shell','am','instrument','-w','-r','-e','class',cases.join(',')];
  if(plan.fixture)args.push('-e','media_fixture',plan.fixture);
  const output=await execute(environment.ADB_BIN||'adb',[...args,plan.component],work,true);
  const result=verifyAndroidReport(output,cases);
  return {tests:result.tests,...suite==='performance'?{performance:verifyMetrics(platform,result.metrics,cases)}:{}};
 }
 const bundle=join(work,suite+'.xcresult');
 if(existsSync(bundle))throw Error('结果现场已存在，不能覆盖上次验收');
 await execute('/usr/bin/xcrun',['xcodebuild','test-without-building','-xctestrun',realpathSync(plan.artifact),
  '-destination','id='+plan.device,'-resultBundlePath',bundle,'-parallel-testing-enabled','NO',
  ...cases.map(id=>'-only-testing:'+id)],work,true);
 const result=verifyAppleReport(JSON.parse(await execute('/usr/bin/xcrun',['xcresulttool','get','test-results','tests','--path',bundle,'--compact'],work,true)),cases);
 if(suite==='performance')result.performance=verifyMetrics(platform,JSON.parse(await execute('/usr/bin/xcrun',['xcresulttool','get','test-results','metrics','--path',bundle,'--compact'],work,true)),cases);
 return result;
}

const testInputError=message=>Object.assign(Error(message),{code:'TEST_INPUT'});

// 只编译本轮已装配工程的测试；不签名、安装或启动设备。 / Only compile the tests of this round of assembled projects; do not sign, install or start the equipment.
// ui在模拟器SDK编译隔离宿主；unit/all用真机SDK只编译完整Runner，不连接设备。 / Ui compiles and isolates the host in the simulator SDK; unit/all only compiles the complete Runner with the real machine SDK and does not connect to the device.
export async function buildTests(platform,{work=process.env.WORK,scope='all',environment=process.env,execute=run}={}){
 if(!['ios','android'].includes(platform)||!['all','ui','unit'].includes(scope))throw Error('未知测试编译目标');
 if(!work||!existsSync(work))throw testInputError('测试编译需要独占WORK');
 work=realpathSync(work);
 const project=join(work,'project');
 if(!existsSync(project)||realpathSync(project)===realpathSync(fileURLToPath(new URL('../../',import.meta.url))))throw Error('测试编译只能写本轮普通工程');
 if(environment.GITHUB_ACTIONS==='true')throw Error('测试编译入口不消费正式签名环境');
 const marker=join(work,'tests-active.json');
 writeFileSync(marker,JSON.stringify({pid:process.pid}),{flag:'wx',mode:0o600});
 let preserve=false;
 try{
  if(platform==='android'){
   if(scope!=='all')throw Error('Android测试统一编译Release androidTest');
   if(!environment.GRADLE_BIN)throw testInputError('须交付已安装GRADLE_BIN，禁止wrapper隐式下载');
   if(!environment.FLUTTER_ROOT)throw testInputError('须交付已准备Flutter工具及原锁Pub输入');
   const flutter=join(environment.FLUTTER_ROOT,'bin/flutter');
   // 先按原锁解析；官方config-only只更新Release插件登记与配置，不构建或签署APK。 / First, parse according to the original lockfile; the official config-only only updates the registration and configuration of the Release plug-in, and does not build or sign APK.
   await execute(flutter,['pub','get','--enforce-lockfile'],project,false,environment,'Android原锁确认');
   const lock=readFileSync(join(project,'pubspec.lock'));
   await execute(flutter,['build','apk','--config-only','--release','--target-platform','android-arm64'],
    project,false,environment,'Android Release配置准备');
   // Pub会规范化空行；所有版本、来源、摘要和路径记录必须保持逐行一致。 / Pub will standardize blank lines; all versions, sources, abstracts and path records must be consistent line by line.
   const records=bytes=>bytes.toString('utf8').split(/\r?\n/).filter(line=>line.trim().length).join('\n');
   if(records(lock)!==records(readFileSync(join(project,'pubspec.lock'))))throw Error('Android配置准备改变了交付原锁记录');
   await execute(environment.GRADLE_BIN,['--no-daemon','--console=plain','-Ptarget-platform=android-arm64',
    ':app:compileReleaseAndroidTestKotlin',':app:compileReleaseAndroidTestJavaWithJavac'],
    join(project,'android'),false,environment,'Android测试编译');
   return {platform,scope,status:'compiled',kind:'classes',output:join(project,'build/app')};
  }
  const simulator=scope==='ui';
  if(!simulator&&!existsSync(join(project,'ios/Pods/Manifest.lock')))throw testInputError('iOS完整原生测试缺少原锁Pods输入');
  if(!simulator&&(!existsSync(join(project,'ios/Podfile.lock'))||!readFileSync(join(project,'ios/Podfile.lock')).equals(readFileSync(join(project,'ios/Pods/Manifest.lock')))))throw testInputError('iOS Pods与交付锁不一致');
  if(!simulator&&!existsSync(join(environment.FLUTTER_ROOT||'','bin/cache/artifacts/engine/ios-release/Flutter.xcframework')))throw testInputError('iOS完整原生测试缺少已准备Flutter Release引擎');
  const container=simulator?['-project',join(project,'ios/Runner.xcodeproj')]:['-workspace',join(project,'ios/Runner.xcworkspace')];
  if(!existsSync(container[1]))throw testInputError('iOS测试缺少对应工程入口');
  const sdk=simulator?'iphonesimulator':'iphoneos';
  const targets=[];
  if(scope!=='ui')targets.push(['331C8080294A63A400263BE5','RunnerTests']);
  if(scope!=='unit')targets.push(['A81100060000000000000000','RunnerUITests']);
  const reference=([id,name])=>'<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="'+id+'" BuildableName="'+name+'.xctest" BlueprintName="'+name+'" ReferencedContainer="container:Runner.xcodeproj"/>';
  const scheme=join(project,'ios/Runner.xcodeproj/xcshareddata/xcschemes/CitizenTests.xcscheme');
  mkdirSync(dirname(scheme),{recursive:true});
  writeFileSync(scheme,'<?xml version="1.0" encoding="UTF-8"?><Scheme version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>'+targets.map(t=>'<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">'+reference(t)+'</BuildActionEntry>').join('')+'</BuildActionEntries></BuildAction><TestAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES"><Testables>'+targets.map(t=>'<TestableReference skipped="NO">'+reference(t)+'</TestableReference>').join('')+'</Testables></TestAction></Scheme>');
  const output=join(work,'ios-tests');
  await execute('/usr/bin/xcrun',['xcodebuild',...container,
   '-scheme','CitizenTests','-configuration','Release','-sdk',sdk,
   '-destination',simulator?'generic/platform=iOS Simulator':'generic/platform=iOS','-derivedDataPath',output,
   '-disableAutomaticPackageResolution','-skipPackageUpdates','build-for-testing',
   'SUPPORTED_PLATFORMS='+sdk,'ENABLE_TESTABILITY=YES','CODE_SIGNING_ALLOWED=NO','CODE_SIGNING_REQUIRED=NO','CODE_SIGN_IDENTITY='],
   project,false,environment,'iOS测试编译');
  return {platform,scope,status:'compiled',kind:'xctestrun',output:join(output,'Build/Products')};
 }catch(error){
  preserve=error.keepWork===true;
  throw error;
 }finally{
  if(!preserve)rmSync(marker,{force:true});
 }
}

// 宿主测试只使用本轮包解析出的Isar和已选SDK原生夹具。 / The host test only uses Isar and the selected SDK native fixtures parsed by this round of packets.
export function prepareIsar(environment){
 const work=environment.WORK;
 const config=pathToFileURL(join(work,'project/.dart_tool/package_config.json'));
 const entry=JSON.parse(readFileSync(config,'utf8')).packages.find(value=>value.name==='isar_community_flutter_libs');
 if(!entry)throw Error('原锁缺少Isar');
 const library=join(work,'libisar.dylib');
 copyFileSync(join(fileURLToPath(new URL(entry.rootUri,config)),'macos/libisar.dylib'),library);
 return library;
}

export async function prepareTestInputs(environment=process.env){
 const {WORK:work,PLATFORM:platform,CITIZENCHAIN_ROOT:chain,CITIZENSDK_TEST_LIBRARY:sdk}=environment;
 if(!['ios','android'].includes(platform))throw Error('测试输入需要明确平台');
 if(!work||!chain)throw testInputError('not_ready: 缺少本轮链测试输入');
 for(const name of ['permission.json','scale.json'])statSync(join(chain,'runtime/genesis/gold',name));
 if(!sdk||!existsSync(sdk)||!statSync(sdk).isFile())throw testInputError('not_ready: 缺少SDK测试夹具');
 return {...environment,ISAR_CORE_LIB_PATH:prepareIsar(environment)};
}

// 宿主测试冻结正式SDK回执中的源码闭包，只实现App的系统资源夹具。
// Android/iOS运行产物仍直接使用正式AAR/XCFramework，不使用本测试库。
async function prepareCitizenSdkTestFixture({sdkRoot,work,environment=process.env,execute=run}) {
 const receipt=JSON.parse(readFileSync(join(work,'sdk-sources.json'),'utf8')).citizensdk;
 const archive=receipt?.assets?.find(asset=>asset.name.endsWith('.zip'));
 if(!archive)throw testInputError('缺少冻结的正式SDK输入');
 const proof=JSON.parse(readFileSync(join(work,'downloads',archive.name.slice(0,-4)+'.json'),'utf8'));
 const chainSHA=proof.dependencies?.citizenchain?.commit;
 if(proof.git_commit_sha!==receipt.git_commit_sha||!/^[a-f0-9]{40}$/u.test(chainSHA??''))throw testInputError('SDK测试源码闭包不完整');
 const site=join(work,'sdk-test'),source=join(site,'citizensdk'),chain=join(site,'citizenchain'),inputs=join(site,'inputs');
 mkdirSync(inputs,{recursive:true});
 const env={...environment,CARGO_NET_OFFLINE:'true'};
 const call=(command,args,cwd=site,capture=false)=>execute(command,args,cwd,capture,env,'SDK宿主测试装配');
 for(const [repository,sha,output]of [[sdkRepository,proof.git_commit_sha,source],[chainRepository,chainSHA,chain]]){
  await call('git',['clone','--filter=blob:none','--no-checkout','https://github.com/'+repository+'.git',output]);
  await call('git',['-C',output,'checkout','--detach',sha]);
 }
 const core=join(source,'core'),header=join(inputs,'sdk.h');
 const manifest=join(core,'Cargo.toml'),lock=join(core,'Cargo.lock'),abi=join(core,'abi.h');
 if(![manifest,lock,abi].every(path=>existsSync(path)))throw testInputError('正式 SDK 未交付统一 Core 源码');
 if(environment.GITHUB_ACTIONS==='true'){
  // Runner 按正式 SDK 原锁准备依赖，宿主编译继续离线执行。
  await execute('cargo',['fetch','--locked','--manifest-path',manifest],site,false,
   {...env,CARGO_NET_OFFLINE:'false'},'SDK宿主测试依赖准备');
 }
 copyFileSync(abi,header);
 writeFileSync(manifest,readFileSync(manifest,'utf8').replace(/^version = "[^"]+"$/mu,'version = "'+proof.software_version+'"'));
 writeFileSync(lock,readFileSync(lock,'utf8').replace(/(name = "citizensdk"\n)version = "[^"]+"/u,'$1version = "'+proof.software_version+'"'));
 const rust=join(site,'rust');
 await call('cargo',['rustc','--offline','--locked','--manifest-path',manifest,'--target-dir',rust,'--features','image','--lib','--crate-type','staticlib']);
 const metadata=/pub const FIXTURE_PERSONAL_HEX: &str =\s*r####"([\s\S]*?)"####;/u.exec(readFileSync(join(source,'core/lib.rs'),'utf8'))?.[1];
 if(!metadata)throw testInputError('SDK所属metadata金标缺失');
 writeFileSync(join(inputs,'personal.hex'),metadata);
 const assetDirectory=join(inputs,'assets/chains');
 if(proof.platform==='android'){
  const aar=join(sdkRoot,'maven/org/citizen/sdk/citizensdk',proof.software_version,'citizensdk-'+proof.software_version+'.aar');
  await call('unzip',['-q',aar,'assets/chains/*','-d',inputs]);
 }else cpSync(join(sdkRoot,'CitizenSDK.xcframework/ios-arm64/CitizenSDK.framework/chains'),assetDirectory,{recursive:true});
 let zxing=environment.CITIZENSDK_ZXING_LIBRARY;
 if(!zxing){
  // 版本和来源读取SDK自己的公开工作流，不建立另一份依赖版本声明。
  const workflow=readFileSync(join(source,'.github/workflows',proof.platform+'.yml'),'utf8');
  const url=/https:\/\/github[.]com\/zxing-cpp\/zxing-cpp\/releases\/download\/v[0-9.]+\/zxing-cpp-[0-9.]+[.]tar[.]gz/u.exec(workflow)?.[0];
  if(!url)throw testInputError('SDK未声明ZXing来源');
  const archive=join(site,'zxing.tgz'),name=new URL(url).pathname.split('/').at(-1).replace('.tar.gz','');
  const cached=environment.CITIZENSDK_ZXING_SOURCE;
  if(cached)cpSync(cached,join(site,name),{recursive:true});
  else {await call('curl',['-fsSL','--retry','3','--proto','=https',url,'-o',archive]);await call('tar',['-xzf',archive,'-C',site]);}
  const output=join(site,'zxing');
  await call('cmake',['-S',join(site,name,'core'),'-B',output,'-G','Ninja',
   '-DCMAKE_BUILD_TYPE=Release','-DCMAKE_POSITION_INDEPENDENT_CODE=ON','-DBUILD_SHARED_LIBS=OFF',
   ...[...workflow.matchAll(/-D(ZXING_[A-Z0-9_]+=[A-Z]+)/gu)].map(match=>'-D'+match[1])]);
  await call('cmake',['--build',output,'--parallel']);
  zxing=join(output,'libZXing.a');
 }
 const darwin=process.platform==='darwin',library=join(site,darwin?'host.dylib':'host.so');
 const clang=environment.CXX||'clang++',flags=['-std=c++17','-DAPP_SDK_TEST','-I'+inputs];
 let sysroot;
 if(darwin){sysroot=(await call('xcrun',['--sdk','macosx','--show-sdk-path'],site,true)).trim();flags.push('-isysroot',sysroot);}
 await call(clang,[...flags,darwin?'-dynamiclib':'-shared','-fPIC',join(root,'system/test/sdk.cc'),
  ...(darwin?['-Wl,-force_load,'+join(rust,'debug/libcitizensdk.a')]:['-Wl,--whole-archive',join(rust,'debug/libcitizensdk.a'),'-Wl,--no-whole-archive']),
  zxing,...(darwin?['-framework','Security','-framework','SystemConfiguration','-framework','CoreFoundation','-liconv','-lresolv']:['-ldl','-lpthread','-lm']),
  '-lsqlite3',darwin?'-lc++':'-lstdc++','-lz','-o',library]);
 return {library,inputs,assetDirectory};
}

// 源码编译和预编译夹具均使用同一公开头，在本轮工程生成 Dart 绑定。
async function prepareSdkBindings(work,inputs,environment,execute){
 const header=inputs&&join(resolve(inputs),'sdk.h');
 if(!header||!existsSync(header)||!statSync(header).isFile())throw testInputError('not_ready: 缺少SDK测试夹具公开头 sdk.h');
 const project=join(work,'project'),site=join(work,'sdk-test'),config=join(site,'ffigen.yaml');
 mkdirSync(site,{recursive:true});
 let appleClang='';
 if(process.platform==='darwin'&&environment.DEVELOPER_DIR){
  const sysroot=(await execute('xcrun',['--sdk','macosx','--show-sdk-path'],site,true,environment,'SDK宿主测试装配')).trim();
  appleClang='\nllvm-path:\n  - '+join(environment.DEVELOPER_DIR,'Toolchains/XcodeDefault.xctoolchain/usr/lib')+'\ncompiler-opts:\n  - -isysroot\n  - '+sysroot+'\n';
 }
 writeFileSync(config,'name: Bindings\nexclude-all-by-default: true\nmacros:\n  include:\n    - CITIZENSDK_.*\ntypedefs:\n  include:\n    - citizensdk_.*\noutput: '+join(project,'system/test/bind.dart')+'\nheaders:\n  entry-points:\n    - '+header+'\nfunctions:\n  include:\n    - citizensdk_.*\nstructs:\n  include:\n    - citizensdk_.*\n  rename:\n    "(.*)_t": "$1"\n'+appleClang);
 await execute(join(environment.FLUTTER_ROOT,'bin/cache/dart-sdk/bin/dart'),['run','ffigen','--config',config],join(project,'system'),false,environment,'SDK宿主测试装配');
}

// 直接使用同版Dart启动官方Flutter工具快照。 / Directly use the same version of Dart to start the official Flutter tool snapshot.
export async function hostTests({work},execute=run,environment=process.env){
 const root=resolve(environment.CITIZENAPP_TEST_ROOT||join(work,'project'));
 // Flutter 只能在本轮工程运行，入口先阻止源码根及指向其它目录的链接。 / Flutter can only run in this round of engineering, and the entrance first blocks the source code root and links to other directories.
 const project=join(realpathSync(work),'project');
 const sourceRoot=realpathSync(fileURLToPath(new URL('../../',import.meta.url)));
 if(!existsSync(root)||realpathSync(root)!==project||project===sourceRoot)throw Error('宿主测试只能写本轮普通工程');
 if(!environment.FLUTTER_ROOT)throw Error('宿主测试须显式交付现有FLUTTER_ROOT');
 // 只能分析由产品完整装配的普通工程；缺失模板配置不能冒充严格分析通过。 / Only ordinary projects assembled by the complete assembly of the product can be analyzed; the missing template configuration cannot be pretended to be strictly analyzed and passed.
 const options=join(root,'analysis_options.yaml');
 if(!existsSync(options)||!/^include:[ \t]*package:flutter_lints\/flutter\.yaml[ \t]*\r?$/mu.test(readFileSync(options,'utf8')))throw Error('宿主测试缺少启用官方flutter_lints的analysis_options.yaml，请先完整装配工程');
 const prepared=environment.CITIZENSDK_TEST_LIBRARY
  ?{library:environment.CITIZENSDK_TEST_LIBRARY,inputs:environment.CITIZENSDK_TEST_INPUTS,assetDirectory:environment.CITIZENSDK_ASSET_DIR}
  :await prepareCitizenSdkTestFixture({sdkRoot:environment.CITIZENSDK_SOURCE_DIR||join(work,'packages/citizensdk'),work,environment,execute});
 const fixture=prepared.library;
 environment=await prepareTestInputs({...environment,WORK:work,CITIZENSDK_TEST_LIBRARY:fixture,
  CITIZENSDK_LIBRARY_PATH:fixture,CITIZENSDK_TEST_INPUTS:prepared.inputs,CITIZENSDK_ASSET_DIR:prepared.assetDirectory});
 await prepareSdkBindings(work,prepared.inputs,environment,execute);
 await prepareLanguages(root,{source:sourceRoot,environment,execute});
 const flutter=join(environment.FLUTTER_ROOT,'bin/flutter');
 const dart=join(environment.FLUTTER_ROOT,'bin/cache/dart-sdk/bin/dart');
 const snapshot=join(environment.FLUTTER_ROOT,'bin/cache/flutter_tools.snapshot');
 const source=resolve(environment.CITIZENAPP_SOURCE_ROOT||root);
 const expected=testFiles(root,{assembled:true}),events=join(work,'flutter-report.jsonl');
 await execute(process.execPath,['--test',join(source,'lib/test/release.test.mjs'),join(source,'lib/test/runner.test.mjs'),join(source,'lib/test/workspace.test.mjs'),join(source,'lib/test/update.test.mjs'),join(source,'topup/test/bridge.test.mjs')],source,false,environment);
 await execute(flutter,['analyze','--fatal-infos','--fatal-warnings','--no-pub'],root,false,environment);
 // 身份历史用例仍消费 personal.hex。清算行付款必须读取对应 Runtime 的完整存储声明。
 let metadataPath=environment.CITIZENSDK_METADATA_OUTPUT;
 if(!metadataPath){
  const chain=environment.CITIZENCHAIN_ROOT;
  if(!chain)throw testInputError('缺少当前链 Runtime 源码');
  const raw=(await execute('cargo',['run','--offline','--locked','--quiet','--manifest-path',
   join(chain,'runtime/Cargo.toml'),'--target-dir',join(work,'offbank-runtime'),
   '--example','mldsa_interop','--','--metadata-only'],chain,true,
   {...environment,CARGO_NET_OFFLINE:'true',CITIZENCHAIN_BUILD_RUNTIME_WASM:'0'},'清算行元数据导出')).trim();
  if(!/^0x6d65746110(?:[0-9a-f]{2})+$/u.test(raw))throw testInputError('清算行 Runtime V16 元数据无效');
  metadataPath=join(work,'offbank.hex');
  writeFileSync(metadataPath,raw+'\n');
 }
 if(!statSync(metadataPath).isFile())throw testInputError('清算行元数据文件无效');
 environment={...environment,CITIZENSDK_OFFBANK_METADATA:resolve(metadataPath)};
 const testEnvironment={...environment,CITIZENAPP_SOURCE_ROOT:environment.CITIZENAPP_SOURCE_ROOT||sourceRoot,CITIZENAPP_TEST_WORK_DIR:work,MLS_COMPONENT_DIR:join(work,'mls'),
  CITIZENSDK_TEST_LIBRARY:fixture};
 if(process.platform==='darwin'){
  testEnvironment.MLS_TEST_LIBRARY=await buildMls({project:root,work,platform:'host',environment,execute});
  const bootstrap=`import 'dart:async';
import 'dart:ffi';
import 'dart:io';

Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  DynamicLibrary.open(Platform.environment['CITIZENSDK_TEST_LIBRARY']!);
  await testMain();
}
`;
  // Flutter在每个包的测试进程内加载夹具，系统工具不继承原生库。 / Flutter loads fixtures in the test process of each package, and the system tool does not inherit the native library.
  for(const owner of packageRoots(root))writeFileSync(join(owner,'test','flutter_test_config.dart'),bootstrap,{flag:'wx'});
 }
 const profile=join(root,'user/test/profile_test.dart');
 const isolated=expected.includes(profile);
 const suites=[{files:expected.filter(file=>!isolated||file!==profile),report:events,selector:[]}];
 if(isolated){
  // 各资料组各用一个Flutter进程，避免页面组遗留的原生库状态影响数据组。
  for(const [name,pattern] of [['page','^page '],['data','^data '],['edit','^edit '],['list','^list '],['other','^(?!(page|data|edit|list) )']]){
   suites.push({files:[profile],report:join(work,'flutter-profile-'+name+'.jsonl'),selector:['--name',pattern]});
  }
 }
 let tests=0;
 for(const {files,report,selector} of suites){
  const state=mkdtempSync(join(work,'sdk-test-state-'));
  await execute(dart,[snapshot,'test','--no-pub','--concurrency=1','--fail-fast','--file-reporter','json:'+report,...selector,...files],root,false,{...testEnvironment,CITIZENSDK_TEST_WORK_DIR:state});
  tests+=verifyReport(report,files).tests;
 }
 return {suite:'host',status:'passed',files:expected.length,tests};
}

if(process.argv[1]&&resolve(process.argv[1])===fileURLToPath(import.meta.url)){
 const plan=testPlan(process.argv.slice(2)),{work,suite}=plan;
 const report=join(work,[suite,plan.platform,...suite==='compile'?[plan.scope]:[]].filter(Boolean).join('-')+'-result.json');
 if(existsSync(report))throw Error('本组结果已存在，须使用独占现场');
 try{
  if(suite==='compile'){
   writeFileSync(report,JSON.stringify(await buildTests(plan.platform,plan)));
  }else if(suite!=='host'){
   writeFileSync(report,JSON.stringify({suite,platform:plan.platform,status:'passed',...await deviceTests(plan)}));
  }else{
   const result=await hostTests(plan);
   writeFileSync(report,JSON.stringify(result));console.log(JSON.stringify(result));
  }
 }catch(error){writeFileSync(report,JSON.stringify({suite,platform:plan.platform,status:error.code==='TEST_INPUT'?'not_ready':'failed'}));throw error;}
}
