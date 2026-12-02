import { isShowcaseDemo, supabase } from './supabase'

export type VoteKind = 'player' | 'developer'
export type VotingPhase = 'scheduled' | 'open' | 'closed'
type VoteStatus = 'recorded' | 'already_recorded' | 'unavailable' | Exclude<VotingPhase, 'open'>

export interface ShowcaseProject {
  id: string
  team_name: string
  authors: string
  title: string
  description: string
  download_url: string
  cover_url: string | null
  screenshots: string[]
}

export interface ShowcaseResult {
  project_id: string
  player_votes: number
  developer_votes: number
}

export interface Showcase {
  phase: VotingPhase
  gallery_opens_at: string | null
  gallery_open: boolean
  opens_at: string | null
  closes_at: string | null
  server_time: string
  projects: ShowcaseProject[]
  results: ShowcaseResult[] | null
}

export function httpUrl(value: string) {
  try {
    const url = new URL(value)
    if (url.protocol === 'https:' || url.protocol === 'http:') return url.href
  } catch {
    return undefined
  }
}

export function showcaseUrl(value: string | null) {
  if (!value) return undefined
  if (isShowcaseDemo && /^\/showcase-demo\/[a-z.-]+$/.test(value)) return value
  return httpUrl(value)
}

export async function loadShowcase() {
  const { data, error } = await supabase.rpc('get_game_jam_showcase', {})
  if (error) throw error
  return data as Showcase
}

export async function loadMyWork(teamId: string) {
  const { data, error } = await supabase.rpc('get_my_game_jam_work', { p_team_id: teamId })
  if (error) throw error
  return data as ShowcaseProject | null
}

export async function castVote(projectId: string, kind: VoteKind, ballotId: string) {
  const { data, error } = await supabase.rpc('cast_game_jam_vote', {
    p_project_id: projectId, p_kind: kind, p_ballot_id: ballotId,
  })
  if (error) throw error
  return data as VoteStatus
}
