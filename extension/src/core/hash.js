// 文字列の SHA-256(16 進)。本の鍵(page_id)・段落の鍵に使う。Web の標準の crypto.subtle だけで動く。

export async function sha256Hex(text) {
  const buf = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(text));
  return [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, '0')).join('');
}
