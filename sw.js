self.addEventListener('install',()=>self.skipWaiting());
self.addEventListener('activate',e=>e.waitUntil(self.clients.claim()));
self.addEventListener('push',e=>{
  let d={title:'دردشة العائلة',body:'رسالة جديدة'};
  try{d=e.data.json()}catch{}
  e.waitUntil((async()=>{
    const o={body:d.body||'',icon:'icon-192.png',badge:'icon-192.png',lang:'ar',dir:'rtl',data:{url:d.url||'./'}};
    if(d.call){o.tag='family-call';o.renotify=true;o.requireInteraction=true;o.vibrate=[400,200,400,200,400]}
    else o.tag='family-chat-'+Date.now();
    await self.registration.showNotification(d.title||'دردشة العائلة',o);
  })());
});
self.addEventListener('notificationclick',e=>{
  e.notification.close();
  const url=(e.notification.data&&e.notification.data.url)||'./';
  const m=/[?&]call=([0-9a-f-]{36})/.exec(url);
  e.waitUntil((async()=>{
    const cs=await self.clients.matchAll({type:'window',includeUncontrolled:true});
    for(const c of cs){if('focus' in c){if(m)c.postMessage({call:m[1]});return c.focus()}}
    return self.clients.openWindow(url);
  })());
});
