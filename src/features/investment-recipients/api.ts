import { supabase } from '@/lib/supabase'

export interface InvestmentRecipient {
  id: string
  created_at: string
  branch_id: string
  name: string
  description: string | null
  is_active: boolean
}

export type InvestmentRecipientInsert = Omit<InvestmentRecipient, 'id' | 'created_at'>

export async function getInvestmentRecipients(branchId: string) {
  const { data, error } = await supabase
    .from('investment_recipients')
    .select('*')
    .eq('branch_id', branchId)
    .order('name')
  if (error) throw error
  return data as InvestmentRecipient[]
}

export async function createInvestmentRecipient(recipient: InvestmentRecipientInsert) {
  const { data, error } = await supabase
    .from('investment_recipients')
    .insert(recipient)
    .select()
    .single()
  if (error) throw error
  return data as InvestmentRecipient
}

export async function updateInvestmentRecipient(
  id: string,
  updates: Partial<InvestmentRecipientInsert>,
) {
  const { data, error } = await supabase
    .from('investment_recipients')
    .update(updates)
    .eq('id', id)
    .select()
    .single()
  if (error) throw error
  return data as InvestmentRecipient
}

export async function toggleInvestmentRecipientActive(id: string, is_active: boolean) {
  return updateInvestmentRecipient(id, { is_active })
}

export async function deleteInvestmentRecipient(id: string) {
  const { error } = await supabase.from('investment_recipients').delete().eq('id', id)
  if (error) throw error
}

export interface InvestmentBalance {
  investment_recipient_id: string
  name: string
  total_invested: number
  total_returned: number
  net_invested: number
}

// Per-recipient invested/returned/net for the active branch. Aggregated
// server-side (investment_balances RPC) so it is correct past 1000 rows.
// Sign convention unchanged: negative amount = Investi (money out), else = Retour.
export async function getInvestmentBalances(branchId: string): Promise<InvestmentBalance[]> {
  const { data, error } = await supabase.rpc('investment_balances', { p_branch_id: branchId })
  if (error) throw error

  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    investment_recipient_id: String(r.investment_recipient_id),
    name: String(r.name),
    total_invested: Number(r.total_invested ?? 0),
    total_returned: Number(r.total_returned ?? 0),
    net_invested: Number(r.net_invested ?? 0),
  }))
}
