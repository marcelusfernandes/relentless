import {Marked} from './vendor/marked.esm.js';
import DOMPurify from './vendor/purify.es.mjs';

const escape = text => String(text).replace(/[&<>"']/g, c =>
  ({'&':'&amp;', '<':'&lt;', '>':'&gt;', '"':'&quot;', "'":'&#39;'}[c]));

const parser = new Marked({
  gfm: true, breaks: true,
  renderer: {
    html({text}) {
      if (text.trimStart().startsWith('<!--')) return '';
      // Keep the small set of layout tags that authors use in GitHub issues.
      return /^\s*<\/?(?:br|details|summary|kbd|sub|sup)\s*\/?>\s*$/i.test(text) ? text : escape(text);
    },
    image({href, text}) {
      // An issue must never cause the browser to fetch an external image on its own.
      return `<a href="${escape(href)}">${escape(text || 'Ver imagem')}</a>`;
    }
  }
});
const tags = ['p','br','strong','b','em','i','del','s','hr','a','ol','ul','li','input',
  'h1','h2','h3','h4','h5','h6','code','pre','blockquote','table','thead','tbody','tr',
  'th','td','details','summary','kbd','sub','sup'];

function resolveLink(href, repo) {
  if (!href || href.startsWith('#')) return null;
  try {
    const base = repo ? `https://github.com/${repo}/blob/HEAD/` : undefined;
    const url = new URL(href, base);
    return ['http:', 'https:', 'mailto:'].includes(url.protocol) ? url.href : null;
  } catch {
    return null;
  }
}

// All issue and comment bodies are untrusted, including the ones entered in the demo.
export function markdown(source, repo) {
  if (!source) return '';
  try {
    const fragment = DOMPurify.sanitize(parser.parse(source), {
      ALLOWED_TAGS: tags, ALLOWED_ATTR: ['href','title','start','align','type','checked','disabled'],
      ALLOW_DATA_ATTR: false, ALLOW_ARIA_ATTR: false, RETURN_DOM_FRAGMENT: true
    });
    for (const link of fragment.querySelectorAll('a')) {
      const destination = resolveLink(link.getAttribute('href'), repo);
      if (!destination) { link.replaceWith(...link.childNodes); continue; }
      link.href = destination;
      link.target = '_blank';
      link.rel = 'noopener noreferrer';
    }
    for (const check of fragment.querySelectorAll('input')) {
      if (check.type !== 'checkbox') { check.remove(); continue; }
      check.disabled = true;
    }
    const container = document.createElement('div');
    container.append(fragment);
    return container.innerHTML;
  } catch {
    return `<pre>${escape(source)}</pre>`;
  }
}
