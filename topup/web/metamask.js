// 复用官方钱包会话，按已签订单协调授权、付款及一次性回执。 / Reuse the official wallet session to coordinate authorization, payment and one-time receipt according to the signed order.

export function createWalletSession({openLink}){
 let sdkPromise,closed=false,connecting,store,writeError,reauthorize=false,reset,probing,probeWake;
 const requests=new Set(),inFlight=new Set();
 let writes=Promise.resolve();
 // SDK公开存储适配器串行完成写入；disconnect内部未等待的缓存写入也须完成后才能恢复。 / SDK public storage adapter serial writing is completed; the cache writing that is not waiting inside disconnect must also be completed before it can be restored.
 const write=action=>{
  const task=writes.then(action);
  writes=task.then(()=>{},()=>{writeError=true;});
  return task;
 };
 const requireAuthorization=()=>{
  reauthorize=true;
  if(!reset||reset.finished){
   let resolve,reject;
   const promise=new Promise((yes,no)=>{resolve=yes;reject=no;});
   promise.catch(()=>{});
   reset={promise,resolve,reject,started:false,finished:false};
  }
  return reset;
 };
 const resetWhenIdle=sdk=>{
  if(!reset||reset.started||inFlight.size||closed)return;
  const current=reset;current.started=true;
  void (async()=>{
   await sdk.disconnect();
   await writes;
   if(writeError)throw Error('钱包会话保存不可用');
  })().then(()=>{current.finished=true;current.resolve();},
   error=>{current.finished=true;current.failed=true;current.reject(error);});
 };
 const deliverLink=url=>{
  const pairing=!url.startsWith('metamask://connect/mwp?id=');
  if(!pairing&&probeWake){
   const wake=probeWake;
   probeWake=undefined;
   void wake.open(url);
   return;
  }
  const request=[...requests].reverse().find(item=>item.active()&&item.openable&&(!pairing||item.openable==='connect'));
  if(!request)return;
  // 授权和付款各交付一次官方唤起；迟到的授权链接不能占用付款阶段。 / Authorization and payment are delivered once each for an official call; late authorization links cannot occupy the payment stage.
  const stage=request.openable;
  request.openable=false;
  void openLink(url,request.orderId,stage).catch(()=>{});
 };
 // 两端用同一只读请求探测钱包，记录中继接受和同 ID 的回执。
 const verifyWallet=(sdk,request,trace)=>{
  if(probing)return probing;
  const run=async()=>{
   const client=sdk.dappClient,stream='metamask-provider',id=trace.id;
   let timer,published=false,received=false,finished=false,onMessage;
   const reply=new Promise(resolve=>{
    onMessage=message=>{
     const data=message?.data;
     if(received||message?.name!==stream||data?.jsonrpc!=='2.0'||data.id!==id||
        (!Object.hasOwn(data,'result')&&!Object.hasOwn(data,'error')))return;
     received=true;
     trace.log(data.error?'reply_error':'reply_received');
     resolve(data);
    };
    client.on('message',onMessage);
   });
   const timeout=new Promise((_,reject)=>{
    timer=setTimeout(()=>{
     trace.log(published?'reply_timeout':'publish_timeout');
     reject(Error('付款前钱包未响应'));
    },probeTimeout);
   });
   try{
    return await Promise.race([timeout,(async()=>{
     trace.log('publish_started');
     try{
      await client.sendRequest({name:stream,data:{jsonrpc:'2.0',id,method:'eth_accounts'}});
     }catch(error){
      if(!finished)trace.log('publish_failed');
      throw error;
     }
     if(finished||!request.active())throw Error('本次付款已结束');
     published=true;
     trace.log('published');
     const wakingForPayment=[...requests].some(item=>item.openable==='payment');
     if(!received&&!wakingForPayment){
      // 唤起用于帮助钱包接收请求，探测只由同 ID 回包判定。
      probeWake={request,open:async url=>{
       if(finished||received||!request.active())return;
       try{
        await openLink(url,request.orderId,'probe');
        trace.log('link_delivered');
       }catch{
        trace.log('link_failed');
       }
      }};
      trace.log('link_requested');
      try{
       sdk.openSimpleDeeplinkIfNeeded();
      }catch{
       if(probeWake?.request===request)probeWake=undefined;
       trace.log('link_failed');
      }
     }
     const value=await reply;
     if(Object.hasOwn(value,'error')||!Array.isArray(value.result)||
        !value.result.every(account=>typeof account==='string'&&/^0x[0-9a-f]{40}$/i.test(account)))throw Error('付款前钱包探测失败');
     return value.result;
    })()]);
   }finally{
    finished=true;
    clearTimeout(timer);
    client.off('message',onMessage);
    if(probeWake?.request===request)probeWake=undefined;
   }
  };
  probing=run().finally(()=>{probing=undefined;});
  return probing;
 };
 const getSdk=({createSdk,storage,networks})=>{
  if(sdkPromise)return sdkPromise;
  const adapter=storage.adapter;
  store={...adapter,
   get:async key=>{await writes;if(writeError)throw Error('钱包会话保存不可用');return adapter.get(key);},
   set:(key,value)=>write(()=>adapter.set(key,value)),
   delete:key=>write(()=>adapter.delete(key))
  };
  const create=createSdk??(options=>import('@metamask/connect-multichain')
   .then(({createMultichainClient})=>createMultichainClient(options)));
  return sdkPromise=Promise.resolve(create({
   dapp:{name:'CitizenApp',url:'https://www.crcfrcn.com'},
   api:{supportedNetworks:networks},
   ui:{headless:true},analytics:{enabled:false},storage:{...storage,adapter:store},
   mobile:{useDeeplink:true,preferredOpenLink:deliverLink}
  })).then(sdk=>{
   // 在无SDK弹窗的环境也只交付官方生成的配对链接。 / In an environment without SDK pop-up windows, only officially generated pairing links are delivered.
   sdk.on('display_uri',deliverLink);
   return sdk;
  }).catch(error=>{sdkPromise=undefined;throw error;});
 };
 return {
  async pay({orderId,scope,transaction,createSdk,storage,networks,timeoutMs,deadlineMs=Date.now()+timeoutMs,active=()=>true,onPhase=()=>{},onProbe=()=>{},onDispatch=()=>{},onLateReceipt=async()=>{},onLateFailure=async()=>{}}){
   if(closed)throw Error('付款通信已关闭');
   let reject,timer;
   const failed=new Promise((_,fail)=>{reject=fail;});
   const request={reject,orderId,openable:false,expired:false,probing:false,active:()=>!closed&&!request.expired&&Date.now()<deadlineMs&&requests.has(request)&&active()};
   requests.add(request);
   const phase=state=>{if(request.active())try{onPhase(state);}catch{}};
   try{
    const unresolved=new Promise((_,fail)=>{timer=setTimeout(()=>{request.expired=true;fail(Error(request.probing?'付款前钱包未响应':'付款钱包结果待核实'));},Math.max(0,deadlineMs-Date.now()));});
    const payment=(async()=>{
     const sdk=await getSdk({createSdk,storage,networks});
     if(!request.active())throw Error('本次付款已结束');
     const marked=await store.get('reauthorize');
     if(marked!=null&&marked!=='1')throw Error('钱包会话保存不可用');
     if((marked==='1'||reauthorize)&&(!reset||reset.failed))requireAuthorization();
     const recovery=reauthorize?reset:undefined;
     if(recovery){
      resetWhenIdle(sdk);
      await recovery.promise;
      if(!request.active())throw Error('本次付款已结束');
     }
     // 仅真实SDK操作占用清理边界；界面超时不能释放仍在等待回执的请求。 / Only the real SDK operation occupies the cleaning boundary; the interface timeout cannot release the request that is still waiting for receipt.
     inFlight.add(request);
     try{
      let payer=recovery?undefined:authorizedAccount(await sdk.provider.getSession(),scope);
      if(!request.active())throw Error('本次付款已结束');
      if(!payer){
       if(sdk.status==='pending')throw Error('付款钱包结果待核实');
       if(!connecting){
        request.openable='connect';
        phase('connect_requested');
        connecting=Promise.resolve(sdk.connect(Object.values(chains),[])).finally(()=>{connecting=undefined;});
       }
       try{
        await connecting;
       }catch(error){
       if(error?.code==='REQUEST_EXPIRED')phase('connect_expired');
       throw error;
      }
      phase('connect_resolved');
      if(!request.active())throw Error('本次付款已结束');
      payer=authorizedAccount(await sdk.provider.getSession(),scope);
      if(!payer)throw Error('付款钱包未授权所选网络');
      if(recovery&&reset===recovery){
       await store.delete('reauthorize');
       if(reset===recovery){reauthorize=false;reset=undefined;}
      }
      phase('connect_ready');
     }else{
      phase('session_reused');
     }
     if(!request.active())throw Error('本次付款已结束');
     if(reauthorize)throw Error('钱包授权已失效');
     request.probing=true;
     phase('probe_requested');
     let live;
     try{
      const trace=probeTrace((id,stage,elapsed)=>{
       if(stage==='published')phase('probe_published');
       onProbe(id,stage,elapsed);
      });
      live=await verifyWallet(sdk,request,trace);
      if(!request.active())throw Error('本次付款已结束');
      if(!live.some(account=>account.toLowerCase()===payer))throw Error('钱包授权已失效');
      phase('probe_ready');
     }catch(error){
      phase('probe_failed');
      if(error?.message==='付款前钱包未响应'||error?.message==='钱包授权已失效')throw error;
      throw Error('付款前钱包探测失败');
     }finally{
      request.probing=false;
     }
     if(!request.active())throw Error('本次付款已结束');
     if(reauthorize)throw Error('钱包授权已失效');
     request.openable='payment';
     phase('transaction_requested');
     try{
      onDispatch();
      const result=await sdk.invokeMethod({
       scope,
       request:{method:'eth_sendTransaction',params:[{...transaction,from:payer}]}
      });
      if(typeof result!=='string'||!/^0x[0-9a-f]{64}$/i.test(result))throw Error('付款回执缺少有效定位');
      return {txid:result.toLowerCase(),payer};
     }
     finally{phase('result_received');}
     }catch(error){
      if((error?.rpcCode??error?.code)===4100||error?.message==='钱包授权已失效'){
       requireAuthorization();
       // 原始拒绝仍交付原单；写入失败由存储边界阻止后续付款，不能伪装已完成清理。 / The original refusal still delivers the original order; the write failure is blocked by the storage boundary, and the subsequent payment cannot be disguised as the completion of cleaning.
       try{await store.set('reauthorize','1');}catch{}
      }else if(recovery&&reset===recovery){
       // 取消或无效授权仍保留标记；下一次用户操作必须重新清理后再申请。 / Cancellation or invalid authorization still retains the mark; the next user operation must be cleaned up before applying.
       reset=undefined;
      }
      throw error;
     }finally{
      inFlight.delete(request);
      resetWhenIdle(sdk);
     }
    })().then(async receipt=>{
     // 超时只结束界面等待；原付款已发出的结果仍交给原签订单，绝不补发交易。 / The timeout only ends the interface and waits; the result of the original payment will still be handed over to the original order, and the transaction will never be reissued.
     if(request.expired&&!closed&&active())await onLateReceipt(receipt);
     return receipt;
    },async error=>{
     if(request.expired&&!closed&&active())await onLateFailure(error);
     throw error;
    });
    const receipt=await Promise.race([payment,failed,unresolved]);
    return receipt;
   }finally{
    clearTimeout(timer);requests.delete(request);
    // 界面等待结束只停止本单的新唤起，原请求回执仍可收取，不终止共享连接。 / The interface waits for the end and only stops the new call of this order. The original request receipt can still be collected, and the shared connection will not be terminated.
   }
  },
  close(){closed=true;for(const request of requests)request.reject(Error('本次付款已结束'));requests.clear();}
 };
}

// 只取所选链当前会话中有权发交易的CAIP-10账户。 / Only take the CAIP-10 account that has the right to issue transactions in the current session of the selected chain.
function authorizedAccount(session,scope){
 const grant=session?.sessionScopes?.[scope];
 if(!grant?.methods?.includes('eth_sendTransaction'))return undefined;
 const account=grant.accounts?.find(value=>
  typeof value==='string'&&value.startsWith(scope+':')&&
  /^0x[0-9a-f]{40}$/i.test(value.slice(scope.length+1)));
 return account?.slice(scope.length+1).toLowerCase();
}

export const chains=Object.freeze({ethereum:'eip155:1'});
export const walletTimeout=160000;
const probeTimeout=12000;
function probeTrace(onProbe){
 const id=globalThis.crypto.randomUUID().replaceAll('-','');
 const started=Date.now();
 return {id,log:stage=>onProbe(id,stage,Math.max(0,Date.now()-started))};
}
export function selection(value){
 if(!value||Object.keys(value).sort().join()!=='network,package_id,token'||!['USDT','USDC'].includes(value.token)||!Object.hasOwn(chains,value.network)||!/^pkg_[1-9][0-9]{0,14}$/.test(value.package_id)||BigInt(value.package_id.slice(4))*100000n>18446744073709551615n)throw Error('付款选择无效');
 return Object.freeze({...value});
}
export function paymentTransaction(value,chosen){
 const expected='0x'+Number(chains[chosen.network].split(':')[1]).toString(16);
 if(!value||Object.keys(value).sort().join()!=='chainId,data,to,value'||value.chainId!==expected||value.value!=='0x0'||!/^0x[0-9a-f]{40}$/.test(value.to)||!/^0xa9059cbb[0-9a-f]{192}$/.test(value.data))throw Error('付款交易与所选网络不一致');
 return Object.freeze({...value});
}
// 调用方已签名保存订单；本层只执行其冻结交易并交付该订单回执。 / The caller has signed and saved the order; this layer only executes its frozen transaction and delivers the receipt of the order.
export async function paymentFlow({ask,orderId,networks,selection:value,transaction:prepared,onPhase,onProbe,onDispatch,onLateFailure,active=()=>true,createSdk,wallet=metamask,storage,timeoutMs=walletTimeout,deadlineMs}){
 const chosen=selection(value);
 const transaction=paymentTransaction(prepared,chosen);
 if(!active())throw Error('本次付款已结束');
 const receive=async receipt=>{
  if(!active())throw Error('本次付款已结束');
  if(!/^0x[0-9a-f]{64}$/.test(receipt?.txid)||receipt.payer!==undefined&&!/^0x[0-9a-f]{40}$/.test(receipt.payer))throw Error('付款回执缺少有效定位');
  const saved=await ask('submitted',{network:chosen.network,chain:chains[chosen.network],...receipt,transaction});
  if(saved?.submitted!==true)throw Error('付款回执尚未保存');
  return receipt.txid;
 };
 const receipt=await wallet.pay({orderId,scope:chains[chosen.network],networks,transaction,onPhase,onDispatch,createSdk,storage,timeoutMs,deadlineMs,active,onProbe,onLateReceipt:receive,onLateFailure});
 return receive(receipt);
}
export function connectFailure(error){
 const code=error?.rpcCode??error?.code;
 const known=[4001,4100,4200,4900,4901,4902,-32601,-32602,-32603,-32000,-32001,-32002,-32003,-32004,-32005,-32006];
 // 只交付固定RPC码及精确匹配的SDK原因，绝不发送异常正文或会话信息。 / Only deliver fixed RPC code and exact matching SDK reasons, and never send abnormal text or session information.
 const detail=error?.message==='付款钱包结果待核实'?'wallet_timeout':
  error?.message==='付款回执缺少有效定位'?'receipt_invalid':
  error?.message==='付款前钱包未响应'?'probe_timeout':
  error?.message==='付款前钱包探测失败'?'probe_failed':null;
 const outcome=code===4100||error?.message==='钱包授权已失效'?'wallet_unauthorized':error==='rejected'||code===4001?'user_rejected':[-32601,-32602,4200,4902].includes(code)?'payment_failed':'other';
 return {error:outcome,rpc_code:known.includes(code)?code:null,detail};
}

// 通信会话仅负责来源校验；每个实际签后order_id拥有自己的等待和取消。 / The communication session is only responsible for source verification; each actual post-signing order_id has its own waiting and cancellation.
let host,sequence=0;
const pending=new Map(),payments=new Map();
const ask=(kind,payload={},orderId)=>new Promise((resolve,reject)=>{
 if(!host){reject(Error('付款通信已关闭'));return;}
 const id=++sequence,timer=setTimeout(()=>{pending.delete(id);reject(Error('付款回执等待超时'));},walletTimeout);
 pending.set(id,{resolve,reject,timer});window.TopupBridge.postMessage(JSON.stringify({session:host,id,kind,...(orderId?{order_id:orderId}:{}),...payload}));
});
const metamask=createWalletSession({openLink:(url,orderId,stage)=>ask('wallet_link',{url,stage},orderId)});
const adapter={
 platform:'web',
 get:key=>ask('wallet_storage',{key:'mwp/'+key}),
 set:(key,value)=>ask('wallet_storage',{key:'mwp/'+key,value}),
 delete:key=>ask('wallet_storage',{key:'mwp/'+key,value:null})
};
const storage={
 adapter,
 async getAnonId(){
  const existing=await adapter.get('anonId');
  if(existing)return existing;
  const id=globalThis.crypto.randomUUID();
  await adapter.set('anonId',id);
  return id;
 },
 setAnonId:value=>adapter.set('anonId',value),
 removeAnonId:()=>adapter.delete('anonId'),
 getExtensionId:()=>adapter.get('extensionId'),
 setExtensionId:value=>adapter.set('extensionId',value),
 removeExtensionId:()=>adapter.delete('extensionId'),
 getTransportType:()=>adapter.get('transport'),
 setTransportType:value=>adapter.set('transport',value),
 removeTransportType:()=>adapter.delete('transport'),
 getDebug:()=>adapter.get('DEBUG')
};
export function cancel(orderId){const payment=payments.get(orderId);if(payment)payment.cancelled=true;}
export function cancelPending(orderId){
 const payment=payments.get(orderId);
 if(!payment||payment.sent)return false;
 payment.cancelled=true;
 return true;
}
export function close(){for(const payment of payments.values())payment.cancelled=true;host=undefined;for(const item of pending.values()){clearTimeout(item.timer);item.reject(Error('付款通信已关闭'));}pending.clear();metamask.close();}
function bindHost(session){
 if(host&&host!==session)throw Error('付款通信会话不匹配');
 host=session;
 window.CitizenTopup.reply=(session,id,response)=>{
  if(session!==host)return;
  const item=pending.get(id);if(!item)return;pending.delete(id);clearTimeout(item.timer);
  response.ok?item.resolve(response.value):item.reject(Error('付款流程已停止'));
 };
}
function reportProbe(orderId,id,stage,elapsed){
 window.TopupBridge.postMessage(JSON.stringify({session:host,id:++sequence,kind:'probe_phase',
  order_id:orderId,rpc_id:id,state:stage,elapsed_ms:elapsed}));
}
export function start(cfg,{wallet=metamask,createSdk}={}){
 if(!/^top_[0-9a-f]{32}$/.test(cfg.order_id))return Promise.reject(Error('充值订单身份无效'));
 const existing=payments.get(cfg.order_id);if(existing)return existing.promise;
 bindHost(cfg.session);
 const payment={cancelled:false,sent:false,promise:undefined};payments.set(cfg.order_id,payment);
 const report=error=>{
  if(!payment.cancelled&&host===cfg.session){const failure=connectFailure(error);window.TopupBridge.postMessage(JSON.stringify({session:host,order_id:cfg.order_id,id:++sequence,kind:'error',stage:'submitted',code:failure.error,rpc_code:failure.rpc_code,detail:failure.detail}));}
 };
 payment.promise=(async()=>{
  try{
   await paymentFlow({ask:(kind,payload)=>ask(kind,payload,cfg.order_id),orderId:cfg.order_id,networks:cfg.networks,selection:cfg.selection,transaction:cfg.transaction,storage,wallet,createSdk,deadlineMs:cfg.deadline_ms,
    onProbe:(id,stage,elapsed)=>{if(host===cfg.session&&!payment.cancelled)reportProbe(cfg.order_id,id,stage,elapsed);},
    active:()=>!payment.cancelled&&host===cfg.session,onDispatch:()=>{payment.sent=true;},onLateFailure:report,onPhase:state=>{
     if(host===cfg.session&&!payment.cancelled)window.TopupBridge.postMessage(JSON.stringify({session:host,order_id:cfg.order_id,id:++sequence,kind:'phase',state}));
    }});
  }catch(error){
   report(error);
  }
 })();
 return payment.promise;
}
