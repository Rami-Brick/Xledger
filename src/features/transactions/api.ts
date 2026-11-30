import { supabase } from '@/lib/supabase'

export const CATEGORIES = [
  'Salaires',
  'Charges fixes',
  'Fournisseurs',
  'Transport',
  'Packaging',
  'Sponsoring',
  'Subscriptions',
  'Prêts',
  'Investissements',
  'Divers',
  'Recettes',
] as const

export type Category = (typeof CATEGORIES)[number]
export const MAIN_VIEW_TRANSACTIONS_FILTER = 'is_internal.is.null,is_internal.eq.false'

export interface Transaction {
  id: string
  created_at: string
  branch_id: string
  date: string
  salary_month: string | null
  category: Category
  amount: number
  description: string | null
  is_internal: boolean
  employee_id: string | null
  fixed_charge_id: string | null
  product_id: string | null
  subcategory_id: string | null
  subscription_id: string | null
  loan_contact_id: string | null
  investment_recipient_id: string | null
  fixed_charge_request_id: string | null
}

export interface TransactionInsert {
  branch_id: string
  date: string
  salary_month?: string | null
  category: Category
  amount: number
  description?: string | null
  is_internal?: boolean
  employee_id?: string | null
  fixed_charge_id?: string | null
  product_id?: string | null
  subcategory_id?: string | null
  subscription_id?: string | null
  loan_contact_id?: string | null
  investment_recipient_id?: string | null
  fixed_charge_request_id?: string | null
}

export interface DeleteTransactionResult {
  reopenedFixedChargeRequest: boolean
}

export async function createTransaction(transaction: TransactionInsert) {
  const { data, error } = await supabase
    .from('transactions')
    .insert(transaction)
    .select()
    .single()

  if (error) throw error
  return data as Transaction
}

export interface GetTransactionsFilters {
  branchId: string
  category?: Category
  startDate?: string
  endDate?: string
  search?: string
  limit?: number
  includeInternal?: boolean
}

export async function getTransactions(filters: GetTransactionsFilters) {
  let query = supabase
    .from('transactions')
    .select(`
      *,
      employees(name),
      fixed_charges(name),
      products(name),
      subcategories(name),
      subscriptions(name),
      loan_contacts(name),
      investment_recipients(name)
    `)
    .eq('branch_id', filters.branchId)
    .order('date', { ascending: false })
    .order('created_at', { ascending: false })

  if (!filters.includeInternal) query = query.or(MAIN_VIEW_TRANSACTIONS_FILTER)
  if (filters.category) query = query.eq('category', filters.category)
  if (filters.startDate) query = query.gte('date', filters.startDate)
  if (filters.endDate) query = query.lte('date', filters.endDate)
  if (filters.search) query = query.ilike('description', `%${filters.search}%`)
  if (filters.limit) query = query.limit(filters.limit)

  const { data, error } = await query
  if (error) throw error
  return data
}

export interface TransactionsPageFilters {
  branchId: string
  category?: Category
  startDate?: string
  endDate?: string
  search?: string
  type?: 'expense' | 'revenue'
  includeInternal?: boolean
  page?: number // 1-based
  pageSize?: number
}

// A History row as returned by the transactions_page RPC: all transaction
// columns plus a pre-resolved entity_name (employee/product/etc.).
export type TransactionPageRow = Transaction & { entity_name: string | null }

// Server-paginated History rows. Search/type/category/date/internal are all
// applied server-side (see transactions_page RPC), so results are correct past
// the 1000-row cap and consistent with getTransactionsSummary.
export async function getTransactionsPage(
  filters: TransactionsPageFilters,
): Promise<TransactionPageRow[]> {
  const page = Math.max(filters.page ?? 1, 1)
  const pageSize = filters.pageSize ?? 50
  const { data, error } = await supabase.rpc('transactions_page', {
    p_branch_id: filters.branchId,
    p_category: filters.category ?? null,
    p_start: filters.startDate ?? null,
    p_end: filters.endDate ?? null,
    p_include_internal: filters.includeInternal ?? false,
    p_type: filters.type ?? null,
    p_search: filters.search ?? null,
    p_limit: pageSize,
    p_offset: (page - 1) * pageSize,
  })
  if (error) throw error
  return ((data as TransactionPageRow[] | null) ?? [])
}

export interface TransactionsSummary {
  total: number
  count: number
}

// Header total + count honoring the same filters as getTransactionsPage, over
// ALL matching rows (server-side aggregation — not just the loaded page).
export async function getTransactionsSummary(
  filters: TransactionsPageFilters,
): Promise<TransactionsSummary> {
  const { data, error } = await supabase.rpc('transactions_summary', {
    p_branch_id: filters.branchId,
    p_category: filters.category ?? null,
    p_start: filters.startDate ?? null,
    p_end: filters.endDate ?? null,
    p_include_internal: filters.includeInternal ?? false,
    p_type: filters.type ?? null,
    p_search: filters.search ?? null,
  })
  if (error) throw error
  const r = (data as Array<Record<string, unknown>> | null)?.[0]
  return { total: Number(r?.total ?? 0), count: Number(r?.count ?? 0) }
}

export async function updateTransaction(id: string, updates: Partial<TransactionInsert>) {
  const { data, error } = await supabase
    .from('transactions')
    .update(updates)
    .eq('id', id)
    .select()
    .single()

  if (error) throw error
  return data as Transaction
}

async function reopenFixedChargeRequest(requestId: string) {
  const { error } = await supabase
    .from('fixed_charge_requests')
    .update({
      status: 'pending',
      approved_amount: null,
      status_changed_by: null,
      status_changed_at: null,
      decision_note: null,
    })
    .eq('id', requestId)
    .eq('status', 'approved')

  if (error) throw error
}

export async function deleteTransaction(id: string): Promise<DeleteTransactionResult> {
  const { data: transaction, error: fetchError } = await supabase
    .from('transactions')
    .select('fixed_charge_request_id')
    .eq('id', id)
    .maybeSingle()

  if (fetchError) throw fetchError

  const { error } = await supabase.from('transactions').delete().eq('id', id)
  if (error) throw error

  if (transaction?.fixed_charge_request_id) {
    await reopenFixedChargeRequest(transaction.fixed_charge_request_id)
    return { reopenedFixedChargeRequest: true }
  }

  return { reopenedFixedChargeRequest: false }
}

export async function getEmployeeSalaryStatus(branchId: string) {
  const { data, error } = await supabase
    .from('employee_salary_status')
    .select('*')
    .eq('branch_id', branchId)
  if (error) throw error
  return data
}

export interface CategorySummaryRow {
  category: string
  count: number
  total: number
}

// Current-month count+total (ABS) per category, main view — aggregated server-side
// (category_summary_current_month RPC). Only returns categories that have rows;
// the page seeds the full CATEGORIES list and merges.
export async function getCategorySummaryCurrentMonth(
  branchId: string,
): Promise<CategorySummaryRow[]> {
  const { data, error } = await supabase.rpc('category_summary_current_month', {
    p_branch_id: branchId,
  })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    category: String(r.category),
    count: Number(r.count ?? 0),
    total: Number(r.total ?? 0),
  }))
}

export interface CategoryPeriodTotals {
  allTime: number
  thisMonth: number
  lastMonth: number
}

// All-time / current-month / previous-month ABS totals for one category, main
// view — aggregated server-side (category_period_totals RPC). Month boundaries
// are computed in SQL on the plain date column (fixes the old UTC off-by-one).
export async function getCategoryPeriodTotals(
  branchId: string,
  category: Category,
): Promise<CategoryPeriodTotals> {
  const { data, error } = await supabase.rpc('category_period_totals', {
    p_branch_id: branchId,
    p_category: category,
  })
  if (error) throw error
  const r = (data as Array<Record<string, unknown>> | null)?.[0]
  return {
    allTime: Number(r?.all_time ?? 0),
    thisMonth: Number(r?.this_month ?? 0),
    lastMonth: Number(r?.last_month ?? 0),
  }
}

export interface SalaryStatusRow {
  employee_id: string
  paid_in_period: number
  payment_count: number
}

// Per-employee salary paid for a salary-month (or all-time when month is null),
// aggregated server-side (see salary_status RPC). Attribution uses the effective
// salary month: COALESCE(salary_month, date) truncated to month — matching
// getEffectiveSalaryMonth. Returns a map keyed by employee_id for easy lookup.
export async function getSalaryStatus(
  branchId: string,
  month: string | null,
): Promise<Map<string, SalaryStatusRow>> {
  // month is 'YYYY-MM' or 'YYYY-MM-01'; pass the first-of-month date, or null for all-time.
  const pMonth = month ? `${month.slice(0, 7)}-01` : null
  const { data, error } = await supabase.rpc('salary_status', {
    p_branch_id: branchId,
    p_month: pMonth,
  })
  if (error) throw error

  const map = new Map<string, SalaryStatusRow>()
  for (const r of (data as Array<Record<string, unknown>> | null) ?? []) {
    const employee_id = String(r.employee_id)
    map.set(employee_id, {
      employee_id,
      paid_in_period: Number(r.paid_in_period ?? 0),
      payment_count: Number(r.payment_count ?? 0),
    })
  }
  return map
}

// Salary paid per employee, grouped by effective salary-month (YYYY-MM-01), main
// view. One call returns every month; the salary form caches this and looks up
// the selected month synchronously. Result set is employees x months — tiny.
// Returns Map<monthKey 'YYYY-MM', Map<employee_id, paid>>.
export async function getSalaryStatusByMonth(
  branchId: string,
): Promise<Map<string, Map<string, number>>> {
  const { data, error } = await supabase.rpc('salary_status_by_month', {
    p_branch_id: branchId,
  })
  if (error) throw error

  const byMonth = new Map<string, Map<string, number>>()
  for (const r of (data as Array<Record<string, unknown>> | null) ?? []) {
    const monthKey = String(r.effective_month).slice(0, 7)
    const employeeId = String(r.employee_id)
    const inner = byMonth.get(monthKey) ?? new Map<string, number>()
    inner.set(employeeId, Number(r.paid ?? 0))
    byMonth.set(monthKey, inner)
  }
  return byMonth
}
