import { serveUpload } from './_upload.ts';
serveUpload('voice', { 'audio/mp4': 'm4a', 'audio/x-m4a': 'm4a', 'audio/aac': 'm4a', 'audio/webm': 'webm', 'audio/ogg': 'ogg' }, 10 * 1024 * 1024,
  (t) => t === 'audio/x-m4a' || t === 'audio/aac' ? 'audio/mp4' : t);
