// =====================================================================
// AINova · exportación de datos a tablas (Excel .xlsx y CSV)
//
// Sin dependencias ni red: un .xlsx es un zip de ficheros XML, y un zip «sin compresión» se escribe a mano.
// Así la exportación funciona igual con la prueba vencida, sin conexión a un CDN y sin cargar código de
// terceros justo cuando alguien intenta llevarse sus datos.
// =====================================================================

const enc = new TextEncoder();

// ---------- ZIP (sin compresión) ----------
const CRC_TABLE = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

export function crc32(bytes) {
  let c = 0xFFFFFFFF;
  for (let i = 0; i < bytes.length; i++) c = CRC_TABLE[(c ^ bytes[i]) & 0xFF] ^ (c >>> 8);
  return (c ^ 0xFFFFFFFF) >>> 0;
}

/** files: [{ name, data: string | Uint8Array }] -> Uint8Array con el .zip */
export function buildZip(files) {
  const now = new Date();
  const dosTime = (now.getHours() << 11) | (now.getMinutes() << 5) | (now.getSeconds() >> 1);
  const dosDate = ((Math.max(1980, now.getFullYear()) - 1980) << 9) | ((now.getMonth() + 1) << 5) | now.getDate();
  const chunks = [];
  const central = [];
  let offset = 0;
  const push = (arr) => { chunks.push(arr); offset += arr.length; };

  for (const f of files) {
    const name = enc.encode(f.name);
    const data = typeof f.data === 'string' ? enc.encode(f.data) : f.data;
    const crc = crc32(data);
    const head = new DataView(new ArrayBuffer(30));
    head.setUint32(0, 0x04034b50, true);
    head.setUint16(4, 20, true);
    head.setUint16(6, 0x0800, true);          // nombres en UTF-8
    head.setUint16(8, 0, true);               // método 0: almacenado
    head.setUint16(10, dosTime, true);
    head.setUint16(12, dosDate, true);
    head.setUint32(14, crc, true);
    head.setUint32(18, data.length, true);
    head.setUint32(22, data.length, true);
    head.setUint16(26, name.length, true);
    head.setUint16(28, 0, true);
    const localOffset = offset;
    push(new Uint8Array(head.buffer)); push(name); push(data);

    const c = new DataView(new ArrayBuffer(46));
    c.setUint32(0, 0x02014b50, true);
    c.setUint16(4, 20, true);
    c.setUint16(6, 20, true);
    c.setUint16(8, 0x0800, true);
    c.setUint16(10, 0, true);
    c.setUint16(12, dosTime, true);
    c.setUint16(14, dosDate, true);
    c.setUint32(16, crc, true);
    c.setUint32(20, data.length, true);
    c.setUint32(24, data.length, true);
    c.setUint16(28, name.length, true);
    c.setUint32(42, localOffset, true);
    central.push(new Uint8Array(c.buffer), name);
  }
  const centralStart = offset;
  central.forEach(push);
  const end = new DataView(new ArrayBuffer(22));
  end.setUint32(0, 0x06054b50, true);
  end.setUint16(8, files.length, true);
  end.setUint16(10, files.length, true);
  end.setUint32(12, offset - centralStart, true);
  end.setUint32(16, centralStart, true);
  push(new Uint8Array(end.buffer));

  const out = new Uint8Array(offset);
  let p = 0;
  for (const ch of chunks) { out.set(ch, p); p += ch.length; }
  return out;
}

// ---------- XLSX ----------
const xmlEsc = (s) => String(s)
  .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F￾￿]/g, '')   // caracteres que el XML no admite
  .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;');

function colName(i) {                     // 0 -> A, 25 -> Z, 26 -> AA
  let s = '';
  for (let n = i + 1; n > 0; n = Math.floor((n - 1) / 26)) s = String.fromCharCode(65 + ((n - 1) % 26)) + s;
  return s;
}

// Nombre de hoja válido en Excel: sin []:*?/\ , máximo 31 caracteres y único.
function sheetNames(names) {
  const used = new Set();
  return names.map((raw) => {
    let base = String(raw || 'Hoja').replace(/[\[\]:*?/\\]/g, ' ').trim().slice(0, 31) || 'Hoja';
    let name = base, n = 2;
    while (used.has(name.toLowerCase())) { const suffix = ` (${n++})`; name = base.slice(0, 31 - suffix.length) + suffix; }
    used.add(name.toLowerCase());
    return name;
  });
}

function sheetXml(rows) {
  const widths = [];
  rows.forEach((r) => r.forEach((v, i) => {
    const len = v == null ? 0 : String(v).length;
    widths[i] = Math.max(widths[i] || 8, Math.min(48, len + 2));
  }));
  const cols = widths.length
    ? '<cols>' + widths.map((w, i) => `<col min="${i + 1}" max="${i + 1}" width="${w}" customWidth="1"/>`).join('') + '</cols>'
    : '';
  const body = rows.map((r, ri) => {
    const cells = r.map((v, ci) => {
      if (v === null || v === undefined || v === '') return '';
      const ref = colName(ci) + (ri + 1);
      if (ri === 0) return `<c r="${ref}" t="inlineStr" s="1"><is><t>${xmlEsc(v)}</t></is></c>`;
      if (typeof v === 'number' && Number.isFinite(v)) return `<c r="${ref}"><v>${v}</v></c>`;
      if (typeof v === 'boolean') return `<c r="${ref}" t="b"><v>${v ? 1 : 0}</v></c>`;
      return `<c r="${ref}" t="inlineStr"><is><t xml:space="preserve">${xmlEsc(v)}</t></is></c>`;   // texto: nunca se evalúa como fórmula
    }).join('');
    return `<row r="${ri + 1}">${cells}</row>`;
  }).join('');
  return '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
    + '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
    + '<sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews>'
    + cols + `<sheetData>${body}</sheetData></worksheet>`;
}

/** sheets: [{ name, rows: [[cabecera...], [fila...]] }] -> Uint8Array con el .xlsx */
export function buildXlsx(sheets) {
  const list = sheets.length ? sheets : [{ name: 'Datos', rows: [['Sin datos']] }];
  const names = sheetNames(list.map((s) => s.name));
  const NS = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
  const R = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
  const head = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
  const files = [
    { name: '[Content_Types].xml', data: head
      + '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      + '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      + '<Default Extension="xml" ContentType="application/xml"/>'
      + '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
      + '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
      + list.map((_, i) => `<Override PartName="/xl/worksheets/sheet${i + 1}.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>`).join('')
      + '</Types>' },
    { name: '_rels/.rels', data: head
      + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      + `<Relationship Id="rId1" Type="${R}/officeDocument" Target="xl/workbook.xml"/></Relationships>` },
    { name: 'xl/workbook.xml', data: head
      + `<workbook xmlns="${NS}" xmlns:r="${R}"><sheets>`
      + names.map((n, i) => `<sheet name="${xmlEsc(n)}" sheetId="${i + 1}" r:id="rId${i + 1}"/>`).join('')
      + '</sheets></workbook>' },
    { name: 'xl/_rels/workbook.xml.rels', data: head
      + '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      + list.map((_, i) => `<Relationship Id="rId${i + 1}" Type="${R}/worksheet" Target="worksheets/sheet${i + 1}.xml"/>`).join('')
      + `<Relationship Id="rId${list.length + 1}" Type="${R}/styles" Target="styles.xml"/></Relationships>` },
    { name: 'xl/styles.xml', data: head
      + `<styleSheet xmlns="${NS}">`
      + '<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
      + '<fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>'
      + '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
      + '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
      + '<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs>'
      + '<cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>' },
    ...list.map((s, i) => ({ name: `xl/worksheets/sheet${i + 1}.xml`, data: sheetXml(s.rows) }))
  ];
  return buildZip(files);
}

// ---------- CSV ----------
/** CSV para Excel (UTF-8 con BOM). Los textos que empiezan con = + - @ se neutralizan: una hoja de cálculo no debe leerlos como fórmula. */
export function toCsv(rows) {
  const cell = (v) => {
    let s = v == null ? '' : String(v);
    if (/^[=+\-@]/.test(s) && !(typeof v === 'number')) s = "'" + s;
    return `"${s.replace(/"/g, '""')}"`;
  };
  return '﻿' + rows.map((r) => r.map(cell).join(',')).join('\r\n');
}

// ---------- Datos del negocio -> hojas ----------
const num = (v) => (v === null || v === undefined || v === '' ? '' : Number(v));
const when = (v) => {
  if (!v) return '';
  const d = new Date(v);
  if (isNaN(d)) return String(v);
  const p = (n) => String(n).padStart(2, '0');
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())} ${p(d.getHours())}:${p(d.getMinutes())}`;
};
const items = (list) => (Array.isArray(list) ? list : []).map((i) => `${i.name} ×${i.qty} @ ${Number(i.price ?? 0).toFixed(2)}`).join('; ');

/**
 * readTable(nombreDeTabla) -> Promise<filas[]>.  Devuelve las hojas listas para buildXlsx / toCsv.
 * Cada hoja es independiente: si una tabla no se puede leer, se avisa en `errors` y el resto se exporta igual.
 */
export async function buildExportSheets(readTable) {
  const errors = [];
  const read = async (t) => { try { return (await readTable(t)) || []; } catch (e) { errors.push(`${t}: ${e?.message || e}`); return []; } };
  const [products, customers, sales, credits, invoices, movements] = await Promise.all(
    ['products', 'customers', 'sales', 'customer_credits', 'invoices', 'inventory_movements'].map(read));
  const custName = new Map(customers.map((c) => [c.id, c.name]));
  const sheets = [
    { name: 'Productos', rows: [['Producto', 'Categoría', 'SKU', 'Precio de compra', 'Precio de venta', 'Existencias', 'Stock mínimo']]
      .concat(products.map((p) => [p.name, p.category, p.sku, num(p.purchase_price), num(p.sale_price), num(p.stock), num(p.min_stock)])) },
    { name: 'Clientes', rows: [['Cliente', 'Teléfono', 'Creado']]
      .concat(customers.map((c) => [c.name, c.phone, when(c.created_at)])) },
    { name: 'Ventas', rows: [['Fecha', 'Método de pago', 'Artículos', 'Total', 'Ganancia']]
      .concat(sales.map((s) => [when(s.created_at), s.payment_method, items(s.items), num(s.total), num(s.profit)])) },
    { name: 'Créditos', rows: [['Fecha', 'Cliente', 'Monto', 'Abonado', 'Pendiente', 'Estado', 'Vence', 'Mora aplicada']]
      .concat(credits.map((c) => [when(c.created_at), custName.get(c.customer_id) || '', num(c.amount), num(c.amount_paid), num(Number(c.amount) - Number(c.amount_paid)), c.status, c.due_date, c.late_fee_applied ? 'Sí' : 'No'])) },
    { name: 'Facturas', rows: [['N° factura', 'Fecha', 'Cliente', 'Artículos', 'Subtotal', 'Impuesto', 'Total']]
      .concat(invoices.map((i) => [i.invoice_number, when(i.created_at), i.customer_name || custName.get(i.customer_id) || '', items(i.items), num(i.subtotal), num(i.tax_amount), num(i.total)])) },
    { name: 'Movimientos de inventario', rows: [['Fecha', 'Producto', 'Tipo', 'Cantidad', 'Stock antes', 'Stock después', 'Motivo']]
      .concat(movements.map((m) => [when(m.created_at), m.product_name, m.type, num(m.quantity), num(m.stock_before), num(m.stock_after), m.reason])) }
  ];
  return { sheets, errors, counts: Object.fromEntries(sheets.map((s) => [s.name, s.rows.length - 1])) };
}

export function downloadBlob(bytesOrString, filename, type) {
  const blob = new Blob([bytesOrString], { type });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 800);
}

export const XLSX_MIME = 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
