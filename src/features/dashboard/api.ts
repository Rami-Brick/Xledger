import { supabase } from '@/lib/supabase'
import { MAIN_VIEW_TRANSACTIONS_FILTER } from '@/features/transactions/api'

export interface DashboardStats {
  totalBalance: number
  revenueThisMonth: number
  expensesThisMonth: number
  netThisMonth: number
}

export interface MonthlySummary {
  month: string
  total_revenue: number
  total_expenses: number
  net: number
}

export interface CategoryBreakdown {
  category: string
  transaction_count: number
  total_amount: number
}

// Shapes returned by the aggregation RPCs. The Supabase client is untyped
// (rpc() returns `any`), so we annotate the rows explicitly at the boundary.
interface DashboardStatsRow {
  total_balance: number | string
  revenue_this_month: number | string
  expenses_this_month: number | string
}
interface MonthlySummaryRow {
  month: string
  total_revenue: number | string
  total_expenses: number | string
  net: number | string
}
interface CategoryBreakdownRow {
  category: string
  transaction_count: number | string
  total_amount: number | string
}

export async function getDashboardStats(branchId: string): Promise<DashboardStats> {
  // Aggregated server-side (see dashboard_stats RPC). This avoids PostgREST's
  // 1000-row cap that made the client-side sum silently wrong past 1000 rows,
  // and buckets the current month on the plain date column (no UTC drift).
  const { data, error } = await supabase.rpc('dashboard_stats', { p_branch_id: branchId })

  if (error) throw error

  const row: DashboardStatsRow = (data as DashboardStatsRow[] | null)?.[0] ?? {
    total_balance: 0,
    revenue_this_month: 0,
    expenses_this_month: 0,
  }
  const revenueThisMonth = Number(row.revenue_this_month)
  const expensesThisMonth = Number(row.expenses_this_month)

  return {
    totalBalance: Number(row.total_balance),
    revenueThisMonth,
    expensesThisMonth,
    netThisMonth: revenueThisMonth - expensesThisMonth,
  }
}

export async function getMonthlySummary(branchId: string): Promise<MonthlySummary[]> {
  // Aggregated server-side (see monthly_summary RPC), ordered ascending. The DB
  // returns every month; the dashboard chart shows the most recent 12.
  const { data, error } = await supabase.rpc('monthly_summary', { p_branch_id: branchId })

  if (error) throw error

  const rows = ((data as MonthlySummaryRow[] | null) ?? []).map((row) => ({
    month: `${String(row.month).slice(0, 7)}-01`,
    total_revenue: Number(row.total_revenue),
    total_expenses: Number(row.total_expenses),
    net: Number(row.net),
  }))

  return rows.slice(-12)
}

export async function getCategoryBreakdown(branchId: string): Promise<CategoryBreakdown[]> {
  // Aggregated server-side (see category_breakdown_current_month RPC). Buckets the
  // current month on the plain date column, fixing the previous UTC-boundary drift.
  const { data, error } = await supabase.rpc('category_breakdown_current_month', {
    p_branch_id: branchId,
  })

  if (error) throw error

  return ((data as CategoryBreakdownRow[] | null) ?? []).map((row) => ({
    category: row.category,
    transaction_count: Number(row.transaction_count),
    total_amount: Number(row.total_amount),
  }))
}

export async function getRecentTransactions(branchId: string) {
  const { data, error } = await supabase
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
    .eq('branch_id', branchId)
    .or(MAIN_VIEW_TRANSACTIONS_FILTER)
    .order('date', { ascending: false })
    .order('created_at', { ascending: false })
    .limit(8)

  if (error) throw error
  return data
}
