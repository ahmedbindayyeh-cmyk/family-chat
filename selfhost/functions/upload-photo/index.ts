import { serveUpload } from './_upload.ts';
serveUpload('photos', { 'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif' }, 8 * 1024 * 1024, (t) => t);
