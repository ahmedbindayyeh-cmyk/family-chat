self.addEventListener('install',()=>self.skipWaiting());
self.addEventListener('activate',e=>e.waitUntil(self.clients.claim()));
self.addEventListener('push',e=>{
  let d={title:'دردشة العائلة',body:'رسالة جديدة'};
  try{d=e.data.json()}catch{}
  e.waitUntil((async()=>{
    await self.registration.showNotification(d.title||'دردشة العائلة',{body:d.body||'',icon:'icon-192.png',badge:'icon-192.png',lang:'ar',dir:'rtl',tag:'family-chat-'+Date.now()});
  })());
});
self.addEventListener('notificationclick',e=>{
  e.notification.close();
  e.waitUntil((async()=>{
    const cs=await self.clients.matchAll({type:'window',includeUncontrolled:true});
    for(const c of cs){if('focus' in c)return c.focus()}
    return self.clients.openWindow('./');
  })());
});
