import {
  Users,
  Building2,
  Truck,
  Package,
  Megaphone,
  ShoppingCart,
  HelpCircle,
  TrendingUp,
  CreditCard,
  Handshake,
  Sprout,
  type LucideIcon,
} from 'lucide-react'
import type { Category } from './api'

interface CategoryConfig {
  label: string
  icon: LucideIcon
  color: string
  textColor: string
  type: 'expense' | 'revenue'
}

export const categoryConfig: Record<Category, CategoryConfig> = {
  Salaires: {
    label: 'Salaires',
    icon: Users,
    color: 'bg-blue-50 hover:bg-blue-100 border-blue-200',
    textColor: 'text-blue-700',
    type: 'expense',
  },
  'Charges fixes': {
    label: 'Charges fixes',
    icon: Building2,
    color: 'bg-purple-50 hover:bg-purple-100 border-purple-200',
    textColor: 'text-purple-700',
    type: 'expense',
  },
  Fournisseurs: {
    label: 'Fournisseurs',
    icon: ShoppingCart,
    color: 'bg-orange-50 hover:bg-orange-100 border-orange-200',
    textColor: 'text-orange-700',
    type: 'expense',
  },
  Transport: {
    label: 'Transport',
    icon: Truck,
    color: 'bg-yellow-50 hover:bg-yellow-100 border-yellow-200',
    textColor: 'text-yellow-700',
    type: 'expense',
  },
  Packaging: {
    label: 'Packaging',
    icon: Package,
    color: 'bg-teal-50 hover:bg-teal-100 border-teal-200',
    textColor: 'text-teal-700',
    type: 'expense',
  },
  Sponsoring: {
    label: 'Sponsoring',
    icon: Megaphone,
    color: 'bg-pink-50 hover:bg-pink-100 border-pink-200',
    textColor: 'text-pink-700',
    type: 'expense',
  },
  Subscriptions: {
    label: 'Subscriptions',
    icon: CreditCard,
    color: 'bg-indigo-50 hover:bg-indigo-100 border-indigo-200',
    textColor: 'text-indigo-700',
    type: 'expense',
  },
  'Prêts': {
    label: 'Prêts',
    icon: Handshake,
    color: 'bg-amber-50 hover:bg-amber-100 border-amber-200',
    textColor: 'text-amber-700',
    type: 'expense', // default — the form will handle the loan/repayment toggle
  },
  Investissements: {
    label: 'Investissements',
    icon: Sprout,
    color: 'bg-emerald-50 hover:bg-emerald-100 border-emerald-200',
    textColor: 'text-emerald-700',
    type: 'expense', // default — the form will handle the Investi/Retour toggle
  },
  Divers: {
    label: 'Divers',
    icon: HelpCircle,
    color: 'bg-gray-50 hover:bg-gray-100 border-gray-200',
    textColor: 'text-gray-700',
    type: 'expense',
  },
  Recettes: {
    label: 'Recettes',
    icon: TrendingUp,
    color: 'bg-green-50 hover:bg-green-100 border-green-200',
    textColor: 'text-green-700',
    type: 'revenue',
  },
}

// Distinct hex per category — shared so circles match across pages.
export const categoryCircleColor: Record<Category, { bg: string; fg: string }> = {
  Salaires:        { bg: '#2D7CF6', fg: '#FFFFFF' },
  'Charges fixes': { bg: '#D94BF4', fg: '#FFFFFF' },
  Fournisseurs:    { bg: '#FF9A18', fg: '#0A0B0A' },
  Transport:       { bg: '#FFC933', fg: '#0A0B0A' },
  Packaging:       { bg: '#38D3D3', fg: '#0A0B0A' },
  Sponsoring:      { bg: '#FF5DA2', fg: '#FFFFFF' },
  Subscriptions:   { bg: '#8B5CF6', fg: '#FFFFFF' },
  'Prêts':         { bg: '#F97316', fg: '#0A0B0A' },
  Investissements: { bg: '#10B981', fg: '#FFFFFF' },
  Divers:          { bg: '#D7D9DF', fg: '#0A0B0A' },
  Recettes:        { bg: '#B8EB3C', fg: '#0A0B0A' },
}