import { supabase } from '@/lib/supabase'

export interface LoanContact {
  id: string
  created_at: string
  branch_id: string
  name: string
  description: string | null
  is_active: boolean
}

export type LoanContactInsert = Omit<LoanContact, 'id' | 'created_at'>

export async function getLoanContacts(branchId: string) {
  const { data, error } = await supabase
    .from('loan_contacts')
    .select('*')
    .eq('branch_id', branchId)
    .order('name')
  if (error) throw error
  return data as LoanContact[]
}

export async function createLoanContact(contact: LoanContactInsert) {
  const { data, error } = await supabase.from('loan_contacts').insert(contact).select().single()
  if (error) throw error
  return data as LoanContact
}

export async function updateLoanContact(id: string, updates: Partial<LoanContactInsert>) {
  const { data, error } = await supabase.from('loan_contacts').update(updates).eq('id', id).select().single()
  if (error) throw error
  return data as LoanContact
}

export async function toggleLoanContactActive(id: string, is_active: boolean) {
  return updateLoanContact(id, { is_active })
}

export async function deleteLoanContact(id: string) {
  const { error } = await supabase.from('loan_contacts').delete().eq('id', id)
  if (error) throw error
}

export interface LoanBalance {
  loan_contact_id: string
  name: string
  total_lent: number
  total_repaid: number
  remaining: number
}

// Loan balance per contact (total lent − total repaid) for the active branch.
// Aggregated server-side (loan_balances RPC) so it is correct past 1000 rows.
// Sign convention unchanged: amount>0 = reçu (lent), else = rendu (repaid, ABS).
export async function getLoanBalances(branchId: string): Promise<LoanBalance[]> {
  const { data, error } = await supabase.rpc('loan_balances', { p_branch_id: branchId })
  if (error) throw error

  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    loan_contact_id: String(r.loan_contact_id),
    name: String(r.name),
    total_lent: Number(r.total_lent ?? 0),
    total_repaid: Number(r.total_repaid ?? 0),
    remaining: Number(r.remaining ?? 0),
  }))
}
