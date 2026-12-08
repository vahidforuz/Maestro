import { createClient } from 'npm:@supabase/supabase-js@2';

type Delivery = {
  id: string; kind: string; invoiceId: string; invoiceNumber: string;
  studentName: string; studioName: string; recipient: string;
  periodStart: string; periodEnd: string; dueDate: string;
  currency: string; totalCents: string; remainingCents: string;
  instructions: string;
};

Deno.serve(async (request) => {
  if (request.method !== 'POST') return new Response('Method not allowed', { status: 405 });
  const secret = Deno.env.get('MAESTRO_INVOICE_WORKER_SECRET');
  if (!secret || request.headers.get('x-maestro-worker-secret') !== secret) {
    return new Response('Unauthorized', { status: 401 });
  }
  const client = createClient(Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!);
  const generation = await client.rpc('maestro_run_invoicing');
  if (generation.error) return new Response(generation.error.message, { status: 500 });
  const reminders = await client.rpc('maestro_queue_invoice_reminders');
  if (reminders.error) return new Response(reminders.error.message, { status: 500 });
  let processed = 0;
  for (let n = 0; n < 50; n++) {
    const claim = await client.rpc('maestro_claim_invoice_delivery');
    if (claim.error) return new Response(claim.error.message, { status: 500 });
    const delivery = claim.data as Delivery | null;
    if (!delivery) break;
    let provider: string | null = null;
    let failure: string | null = null;
    try {
      const base = Deno.env.get('MAESTRO_APP_URL');
      if (!base) throw new Error('MAESTRO_APP_URL is missing');
      const link = new URL(base);
      link.searchParams.set('invoice', delivery.invoiceId);
      const money = (cents: string) => {
        const amount = BigInt(cents);
        const absolute = amount < 0n ? -amount : amount;
        return `${amount < 0n ? '-' : ''}${absolute / 100n}.${String(absolute % 100n).padStart(2, '0')} ${delivery.currency}`;
      };
      const subject = delivery.kind === 'reminder'
        ? `Payment reminder: ${delivery.invoiceNumber}`
        : `Invoice ${delivery.invoiceNumber} from ${delivery.studioName}`;
      const message = `${delivery.studioName}\nStudent: ${delivery.studentName}\n` +
        `Invoice: ${delivery.invoiceNumber}\nPeriod: ${delivery.periodStart} to ${delivery.periodEnd}\n` +
        `Total: ${money(delivery.totalCents)}\nRemaining: ${money(delivery.remainingCents)}\n` +
        `Due: ${delivery.dueDate}\nPayment instructions: ${delivery.instructions}\n\n` +
        `Sign in to Maestro to view and download your invoice: ${link.toString()}`;
      const mode = Deno.env.get('MAESTRO_EMAIL_MODE') ?? 'mock';
      if (mode === 'fail') {
        throw new Error('Simulated email delivery failure');
      }
      if (mode !== 'live') {
        provider = `mock-${delivery.id}`;
      } else {
        const apiKey = Deno.env.get('RESEND_API_KEY');
        const from = Deno.env.get('MAESTRO_FROM_EMAIL');
        if (!apiKey || !from) throw new Error('Invoice email is not configured');
        const response = await fetch('https://api.resend.com/emails', {
          method: 'POST', headers: {
            Authorization: `Bearer ${apiKey}`,
            'Content-Type': 'application/json',
            'Idempotency-Key': `maestro-invoice-${delivery.id}`,
          }, body: JSON.stringify({ from, to: [delivery.recipient], subject, text: message }),
        });
        const data = await response.json();
        if (!response.ok) throw new Error(`Resend ${response.status}: ${JSON.stringify(data)}`);
        provider = String(data.id ?? 'sent');
      }
    } catch (error) {
      failure = error instanceof Error ? error.message : 'Delivery failed';
    }
    const finish = await client.rpc('maestro_finish_invoice_delivery', {
      p_id: delivery.id, p_provider: provider, p_error: failure,
    });
    if (finish.error) return new Response(finish.error.message, { status: 500 });
    processed++;
  }
  return Response.json({ generated: generation.data, reminders: reminders.data, processed });
});
