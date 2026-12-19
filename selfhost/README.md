# دردشة العائلة على جهازك (iMac)

كل شي هنا يشتغل على جهازك: قاعدة البيانات، الصور والصوت والفيديو، التنبيهات، وصفحة التطبيق.
السيرفر يسمع على الجهاز نفسه فقط (`127.0.0.1:8080`)، و Tailscale Funnel يعطيه رابط https ثابت للعائلة.

## المطلوب مرة وحدة
1. Docker Desktop (نسخة Apple Silicon) شغال.
2. Tailscale مثبت ومسجّل دخول.
3. إعدادات الماك: منع النوم التلقائي.

## التشغيل
```sh
cd selfhost
tailscale funnel --bg 8080          # يطبع الرابط، مثل https://imac.tail1234.ts.net
./setup.sh https://imac.tail1234.ts.net
```
`setup.sh` يسوي المفاتيح مرة وحدة في `.env` (لا ترفعه لأي مكان)، ويشغّل كل شي، وينقل الرسائل إذا وُجد مجلد `migration/`.
تقدر تعيد تشغيله أي وقت، ما يمسح شي.

## أوامر مفيدة
- إيقاف: `docker compose down` (البيانات تبقى)
- السجلات: `docker compose logs -f`
- نسخة احتياطية: `docker compose exec -T db pg_dump -U supabase_admin -d postgres -n public -n private > backup.sql`
