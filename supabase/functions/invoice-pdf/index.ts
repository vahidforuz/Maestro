import { createClient } from 'npm:@supabase/supabase-js@2';
import { renderInvoicePdf } from '../_shared/invoice_pdf.ts';

Deno.serve(async (request) => {
  if (request.method === 'OPTIONS') return new Response('', {
    headers: { 'Access-Control-Allow-Origin': '*',
      'Access-Control-Allow-Headers': 'authorization, apikey, content-type' },
  });
  if (request.method !== 'GET') return new Response('Method not allowed', { status: 405 });
  const authorization = request.headers.get('authorization');
  const id = new URL(request.url).searchParams.get('id');
  if (!authorization?.startsWith('Bearer ') ||
    !id?.match(/^[0-9a-f-]{36}$/i)) return new Response('Unauthorized', { status: 401 });
  const client = createClient(Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_ANON_KEY')!,
    { global: { headers: { Authorization: authorization } } });
  const { data: user, error: userError } = await client.auth.getUser(
    authorization.substring('Bearer '.length));
  if (userError || !user.user) return new Response('Unauthorized', { status: 401 });
  const { data: invoice, error } = await client.from('invoices').select('*')
    .eq('id', id).single();
  if (error || !invoice || invoice.status === 'void') {
    return new Response('Invoice unavailable', { status: 404 });
  }
  const { data: items, error: itemError } = await client.from('invoice_items')
    .select('*').eq('invoice_id', id).order('service_date');
  if (itemError) return new Response('Invoice unavailable', { status: 404 });
  const bytes = await renderInvoicePdf(invoice, items ?? []);
  return new Response(bytes as BodyInit, { headers: {
    'Content-Type': 'application/octet-stream',
    'Content-Disposition': `attachment; filename="${invoice.invoice_number ?? 'invoice'}.pdf"`,
    'Cache-Control': 'private, no-store',
    'Access-Control-Allow-Origin': '*',
  } });
});
