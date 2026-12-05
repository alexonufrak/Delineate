// Turns the rich text in an input card into a plain outline the model can read:
// one line per paragraph, list items as "- " or "1. " with two spaces per level.

const BLOCK_TAGS = new Set(['DIV', 'P', 'H1', 'H2', 'H3', 'H4', 'H5', 'H6', 'BLOCKQUOTE', 'PRE']);
const isList = (node) => node.nodeType === 1 && (node.tagName === 'UL' || node.tagName === 'OL');

function inlineText(node) {
  let text = '';
  node.childNodes.forEach((child) => {
    if (child.nodeType === 3) {
      text += child.nodeValue;
    } else if (child.nodeType === 1) {
      if (child.tagName === 'BR') text += '\n';
      else if (isList(child)) return;
      else if (child.tagName === 'B' || child.tagName === 'STRONG') {
        const inner = inlineText(child);
        text += inner.trim() ? `**${inner}**` : inner;
      } else text += inlineText(child);
    }
  });
  return text.replace(/ /g, ' ');
}

export function serializeOutline(root) {
  const lines = [];
  const indent = (depth) => '  '.repeat(depth);

  const pushText = (text, depth) => {
    text.split('\n').forEach((line) => lines.push(line.trim() ? indent(depth) + line.trim() : ''));
  };

  const walkList = (list, depth) => {
    let number = 1;
    Array.from(list.children).forEach((item) => {
      if (isList(item)) {
        walkList(item, depth + 1);
        return;
      }
      if (item.tagName !== 'LI') return;
      const marker = list.tagName === 'OL' ? `${number++}. ` : '- ';
      const text = inlineText(item).split('\n').map((part) => part.trim()).filter(Boolean).join(' ');
      lines.push(indent(depth) + marker + text);
      Array.from(item.children).filter(isList).forEach((nested) => walkList(nested, depth + 1));
    });
  };

  const walk = (node, depth) => {
    let run = '';
    const flush = () => {
      if (run.trim()) pushText(run, depth);
      run = '';
    };
    node.childNodes.forEach((child) => {
      if (child.nodeType === 3) {
        run += child.nodeValue.replace(/ /g, ' ');
      } else if (child.nodeType !== 1) {
        return;
      } else if (isList(child)) {
        flush();
        walkList(child, depth);
      } else if (BLOCK_TAGS.has(child.tagName)) {
        flush();
        if (Array.from(child.children).some((inner) => isList(inner) || BLOCK_TAGS.has(inner.tagName))) {
          walk(child, depth);
        } else {
          const text = inlineText(child);
          if (text.trim()) pushText(text, depth);
          else lines.push('');
        }
      } else if (child.tagName === 'BR') {
        if (run.trim()) flush();
        else lines.push('');
      } else if (child.tagName === 'B' || child.tagName === 'STRONG') {
        const inner = inlineText(child);
        run += inner.trim() ? `**${inner}**` : inner;
      } else {
        run += inlineText(child);
      }
    });
    flush();
  };

  walk(root, 0);

  // Collapse runs of blank lines and trim the ends.
  const tidy = [];
  lines.forEach((line) => {
    if (line === '' && (tidy.length === 0 || tidy[tidy.length - 1] === '')) return;
    tidy.push(line);
  });
  while (tidy.length && tidy[tidy.length - 1] === '') tidy.pop();
  return tidy.join('\n');
}
