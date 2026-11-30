import { supabase } from '@/lib/supabase'
import { MAIN_VIEW_TRANSACTIONS_FILTER } from '@/features/transactions/api'

// Server-side aggregation for the Reports page. Every total is computed in the
// database (see supabase/migrations/20260702_c1_reports_aggregation_rpcs.sql) so
// it is correct at any row count — the old fetch-all-rows-and-sum-in-JS approach
// silently capped at PostgREST's 1000-row limit. All RPCs are SECURITY INVOKER,
// so branch isolation (RLS) still applies. Date ranges are plain YYYY-MM-DD.

export interface MonthlySummaryRow {
  month: string
  total_revenue: number
  total_expenses: number
  net: number
}
export interface CategoryTotal {
  category: string
  total: number
  count: number
}
export interface EmployeeSalaryTotal {
  name: string
  total_paid: number
  count: number
}
export interface ProductExpenseTotal {
  name: string
  total: number
  count: number
}
export interface DailyRevenuePoint {
  date: string
  amount: number
}
export interface SubcategoryBreakdownRow {
  name: string
  total: number
  count: number
}
export interface PieBreakdownRow {
  category: string
  total: number
}

const num = (v: number | string | null | undefined) => Number(v ?? 0)

// Per-month revenue/expense/net (all months). Reuses the same RPC as the dashboard.
export async function getMonthlySummary(branchId: string): Promise<MonthlySummaryRow[]> {
  const { data, error } = await supabase.rpc('monthly_summary', { p_branch_id: branchId })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    month: `${String(r.month).slice(0, 7)}-01`,
    total_revenue: num(r.total_revenue as number),
    total_expenses: num(r.total_expenses as number),
    net: num(r.net as number),
  }))
}

export async function getCategoryExpenseTotals(
  branchId: string,
  start: string,
  end: string,
): Promise<CategoryTotal[]> {
  const { data, error } = await supabase.rpc('report_category_expense_totals', {
    p_branch_id: branchId,
    p_start: start,
    p_end: end,
  })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    category: String(r.category),
    total: num(r.total as number),
    count: num(r.count as number),
  }))
}

export async function getSalaryTotals(
  branchId: string,
  start: string,
  end: string,
): Promise<EmployeeSalaryTotal[]> {
  const { data, error } = await supabase.rpc('report_salary_totals', {
    p_branch_id: branchId,
    p_start: start,
    p_end: end,
  })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    name: String(r.name),
    total_paid: num(r.total_paid as number),
    count: num(r.count as number),
  }))
}

export async function getProductTotals(
  branchId: string,
  start: string,
  end: string,
): Promise<ProductExpenseTotal[]> {
  const { data, error } = await supabase.rpc('report_product_totals', {
    p_branch_id: branchId,
    p_start: start,
    p_end: end,
  })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    name: String(r.name),
    total: num(r.total as number),
    count: num(r.count as number),
  }))
}

export async function getDailyRevenue(
  branchId: string,
  start: string,
  end: string,
): Promise<DailyRevenuePoint[]> {
  const { data, error } = await supabase.rpc('report_daily_revenue', {
    p_branch_id: branchId,
    p_start: start,
    p_end: end,
  })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    date: String(r.date).slice(0, 10),
    amount: num(r.amount as number),
  }))
}

// Flat rows grouped by category; the page nests them into a Map.
export async function getSubcategoryBreakdown(
  branchId: string,
  start: string,
  end: string,
): Promise<Map<string, SubcategoryBreakdownRow[]>> {
  const { data, error } = await supabase.rpc('report_subcategory_breakdown', {
    p_branch_id: branchId,
    p_start: start,
    p_end: end,
  })
  if (error) throw error
  const nested = new Map<string, SubcategoryBreakdownRow[]>()
  for (const r of (data as Array<Record<string, unknown>> | null) ?? []) {
    const category = String(r.category)
    const list = nested.get(category) ?? []
    list.push({ name: String(r.name), total: num(r.total as number), count: num(r.count as number) })
    nested.set(category, list)
  }
  return nested
}

export async function getCategoryPie(
  branchId: string,
  start: string,
  end: string,
): Promise<PieBreakdownRow[]> {
  const { data, error } = await supabase.rpc('report_category_pie', {
    p_branch_id: branchId,
    p_start: start,
    p_end: end,
  })
  if (error) throw error
  return ((data as Array<Record<string, unknown>> | null) ?? []).map((r) => ({
    category: String(r.category),
    total: num(r.total as number),
  }))
}

// CSV export needs every matching row, not an aggregate. Page through in chunks
// of 1000 (PostgREST's cap) until a short page is returned, so the export is
// complete regardless of how many transactions match.
export interface ExportTxRow {
  date: string
  category: string
  description: string | null
  amount: number | string
  employees: { name: string } | null
  fixed_charges: { name: string } | null
  products: { name: string } | null
  subcategories: { name: string } | null
  subscriptions: { name: string } | null
  loan_contacts: { name: string } | null
  investment_recipients: { name: string } | null
}

const EXPORT_SELECT = `
  date, category, amount, description,
  employees(name), fixed_charges(name), products(name),
  subcategories(name), subscriptions(name), loan_contacts(name),
  investment_recipients(name)
`

export async function fetchAllTransactionsForExport(
  branchId: string,
  start: string,
  end: string,
): Promise<ExportTxRow[]> {
  const CHUNK = 1000
  const all: ExportTxRow[] = []
  let offset = 0

  for (;;) {
    const { data, error } = await supabase
      .from('transactions')
      .select(EXPORT_SELECT)
      .eq('branch_id', branchId)
      .or(MAIN_VIEW_TRANSACTIONS_FILTER)
      .gte('date', start)
      .lte('date', end)
      .order('date', { ascending: true })
      .order('created_at', { ascending: true })
      .range(offset, offset + CHUNK - 1)

    if (error) throw error
    const page = (data as unknown as ExportTxRow[]) ?? []
    all.push(...page)
    if (page.length < CHUNK) break
    offset += CHUNK
  }

  return all
}
