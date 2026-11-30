// 验证已验收移动产物的商店上传及真实上传回执。 / Verify the store upload and real upload receipt of mobile artifacts that have been accepted.

import {test} from 'node:test';
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {readFileSync,writeFileSync,mkdirSync,mkdtempSync,rmSync,existsSync} from 'node:fs';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const root=fileURLToPath(new URL('../../',import.meta.url));

function storeStep(platform,name) {
    const workflow=readFileSync(join(root,'.github/workflows',platform+'.yml'),'utf8');
    const step=workflow.split('      - name: '+name+'\n')[1];
    assert.ok(step,'缺少商店上传步骤');
    const block=step.split('\n      - ')[0].split('        run: |\n')[1];
    return block.split('\n').map(line=>line.slice(10)).join('\n');
}

test('iOS 上传已验收 IPA，以 altool 退出状态为准',t=>{
    const script=storeStep('ios','上传正式IPA到App Store Connect');
    const base=join(root,'target/test');mkdirSync(base,{recursive:true});
    const work=mkdtempSync(join(base,'apple-upload-'));t.after(()=>rmSync(work,{recursive:true,force:true}));
    mkdirSync(join(work,'signing'));mkdirSync(join(work,'artifact'));
    const ipa=join(work,'artifact/公民·iOS·v7.8.9.ipa'),calls=join(work,'calls.json');
    writeFileSync(ipa,'fixture IPA');
    writeFileSync(join(work,'xcrun'),'#!'+process.execPath+'\n'+
        'require("node:fs").writeFileSync(process.env.APPLE_CALLS,JSON.stringify(process.argv.slice(2)));process.exit(Number(process.env.FIXTURE_STATUS));\n',{mode:0o700});
    for(const status of [0,7]){
        const env={...process.env,PATH:work+':'+process.env.PATH,WORK:work,CITIZENAPP_VERSION:'7.8.9',
            APPSTORE_KEYID:'fixture',APPSTORE_ISSUERID:'fixture',APPSTORE_PRIVATEKEY:'fixture',
            APPLE_CALLS:calls,FIXTURE_STATUS:String(status)};
        const result=spawnSync('/bin/bash',['-c',script],{env,encoding:'utf8'});
        assert.equal(result.status,status,result.stderr);
        assert.deepEqual(JSON.parse(readFileSync(calls,'utf8')),['altool','--upload-package',ipa,
            '--api-key','fixture','--api-issuer','fixture','--output-format','json']);
        assert.equal(existsSync(join(work,'signing/appstore')),false);
    }
});

test('Google Play 上传本轮 AAB，只使用本次上传回执并提交生产草稿',t=>{
    const script=storeStep('android','上传正式AAB到Google Play');
    const work=mkdtempSync('/tmp/citizenapp-play-');t.after(()=>rmSync(work,{recursive:true,force:true}));
    const aab='公民·Android·v7.8.9.aab',calls=join(work,'calls');
    const bundle=Buffer.from('fixture bundle'),digest=createHash('sha256').update(bundle).digest('hex');
    mkdirSync(join(work,'artifact'));writeFileSync(join(work,'artifact',aab),bundle);
    writeFileSync(join(work,'proof.json'),JSON.stringify({assets:[{name:aab,sha256:digest}]}));
    writeFileSync(join(work,'curl'),'#!'+process.execPath+'\n'+String.raw`
const assert=require('node:assert/strict'),fs=require('node:fs');
const args=process.argv.slice(2),env=process.env,mode=env.MODE,url=new URL(args.at(-1));
const body=flag=>args[args.indexOf(flag)+1];
const prefix='/androidpublisher/v3/applications/com.crcfrcn.citizenapp/edits',track=prefix+'/1/tracks/production';
assert.equal(url.origin,'https://androidpublisher.googleapis.com');
assert.ok(args.includes('Authorization: Bearer fixture'));
fs.appendFileSync(env.CALLS,url.pathname+'\n');
let data={}, status=200;
if(url.pathname===prefix){
 assert.equal(body('--data'),'{}');status=mode==='edit'?403:200;data={id:'1'};
}else if(url.pathname===track&&!args.includes('-X')){
 data={track:'production',releases:mode==='draft'?[{status:'draft',versionCodes:['76']}]:[{status:'completed',versionCodes:['75']}]};
}else if(url.pathname==='/upload'+prefix+'/1/bundles'){
 assert.equal(url.search,'?uploadType=media');
 const input=body('--data-binary');
 assert.equal(input,'@'+env.WORK+'/artifact/公民·Android·v7.8.9.aab');
 assert.equal(fs.readFileSync(input.slice(1),'utf8'),'fixture bundle');
 status=mode==='upload'?503:200;data={versionCode:mode==='version'?76:77,sha256:mode==='digest'?'0'.repeat(64):env.DIGEST};
}else if(url.pathname===track){
 assert.equal(body('-X'),'PUT');data=JSON.parse(body('--data'));
 assert.deepEqual(data,{track:'production',releases:[{status:'completed',versionCodes:['75']},{status:'draft',versionCodes:['77']}]});
}else{
 assert.equal(url.pathname,prefix+'/1:commit');assert.equal(body('-X'),'POST');
 assert.equal(url.searchParams.get('changesNotSentForReview'),'true');
 assert.equal(url.searchParams.get('changesInReviewBehavior'),'ERROR_IF_IN_REVIEW');
 data={id:'1'};
}
fs.writeFileSync(body('-o'),JSON.stringify(data));process.stdout.write(String(status));
`,{mode:0o700});
    const prefix='/androidpublisher/v3/applications/com.crcfrcn.citizenapp/edits';
    const track=prefix+'/1/tracks/production',upload='/upload'+prefix+'/1/bundles';
    for(const mode of ['success','edit','upload','digest','version','draft']){
        writeFileSync(calls,'');
        const result=spawnSync('bash',['-euo','pipefail','-c',script],{cwd:root,encoding:'utf8',
            env:{...process.env,PATH:work+':'+process.env.PATH,WORK:work,CALLS:calls,MODE:mode,DIGEST:digest,
                GOOGLE_PLAY_ACCESS_TOKEN:'fixture',CITIZENAPP_VERSION:'7.8.9',GITHUB_RUN_NUMBER:'77'}});
        if(mode==='success')assert.equal(result.status,0,result.stderr);
        else assert.notEqual(result.status,0,mode);
        if(['edit','upload','draft'].includes(mode))assert.match(result.stderr,{edit:/HTTP 403/,upload:/HTTP 503/,draft:/已有草稿/}[mode]);
        assert.deepEqual(readFileSync(calls,'utf8').trim().split('\n'),
            mode==='success'?[prefix,track,upload,track,prefix+'/1:commit']:
            mode==='edit'?[prefix]:mode==='draft'?[prefix,track]:[prefix,track,upload]);
    }
});

test('Android自动化仍记录正式产物版本，手机更新不消费安装包下载证明',t=>{
    const base=join(root,'target/test');mkdirSync(base,{recursive:true});
    const work=mkdtempSync(join(base,'delivery-'));t.after(()=>rmSync(work,{recursive:true,force:true}));
    const golden={schema:1,product_id:'citizenapp',platform:'android',package_name:'com.crcfrcn.citizenapp',
        version:'7.8.9',version_code:77,source_sha:'a'.repeat(40),run_id:7,run_attempt:1,chain_test_sha:'b'.repeat(40)};
    const title='公民·Android·v'+golden.version;
    mkdirSync(join(work,'artifact'));
    for(const suffix of ['apk','aab'])writeFileSync(join(work,'artifact',title+'.'+suffix),'citizenapp-update-fixture');
    writeFileSync(join(work,'chain-source-sha'),golden.chain_test_sha);
    const sdkSources={citizen_sdk:{source:'release',software_version:'2.0.7',git_commit_sha:'c'.repeat(40)}};
    writeFileSync(join(work,'sdk-sources.json'),JSON.stringify(sdkSources));
    const manifest=storeStep('android','生成本轮正式附件说明');
    const bin=join(work,'bin'), calls=join(work,'apkanalyzer.json');
    mkdirSync(bin);
    writeFileSync(join(bin,'apkanalyzer'),'#!'+process.execPath+'\n'
        +'require("node:fs").writeFileSync(process.env.APK_CALLS,JSON.stringify(process.argv.slice(2)));'
        +'console.log("com.crcfrcn.citizenapp");\n',{mode:0o700});
    const env={...process.env,PATH:bin+':'+process.env.PATH,APK_CALLS:calls,WORK:work,PLATFORM:'android',
        CITIZENAPP_VERSION:golden.version,GITHUB_RUN_NUMBER:String(golden.version_code),
        GITHUB_SHA:golden.source_sha,GITHUB_RUN_ID:String(golden.run_id),GITHUB_RUN_ATTEMPT:String(golden.run_attempt)};
    const result=spawnSync('bash',['-euo','pipefail','-c',manifest],{cwd:root,env,encoding:'utf8'});
    assert.equal(result.status,0,result.stderr);
    assert.deepEqual(JSON.parse(readFileSync(calls,'utf8')),['manifest','application-id',join(work,'artifact',title+'.apk')]);
    const proofPath=join(work,'artifact',title+'.json');
    const published=JSON.parse(readFileSync(proofPath,'utf8'));
    for(const [key,value]of Object.entries(golden))assert.deepEqual(published[key],value);
    assert.deepEqual(published.sdk_sources,sdkSources);
    assert.equal(published.assets.length,2);
    const receipt=JSON.parse(readFileSync(join(work,'proof.json'),'utf8'));
    assert.deepEqual(receipt.assets.slice(0,2),published.assets);
    assert.equal(receipt.assets[2].name,title+'.json');
    const service=readFileSync(join(root,'system/lib/update/service.dart'),'utf8');
    assert.ok(!service.includes('api.github.com')&&!service.includes('downloadUpdate'));
    assert.ok(service.includes('checkStoreUpdate')&&service.includes('itunes.apple.com'));
});
