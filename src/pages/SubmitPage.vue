<script setup lang="ts">
import { ref, computed, watch } from 'vue'
import { useAuth } from '../composables/useAuth'
import { useTeams } from '../composables/useTeams'
import { httpUrl, type ShowcaseProject } from '../lib/showcase'
import { supabase } from '../lib/supabase'

const { user, isLoggedIn, promptAuth } = useAuth()
const { teams, loading: teamsLoading } = useTeams()
const title = ref('')
const authors = ref('')
const description = ref('')
const download = ref('')
const cover = ref('')
const screenshots = ref('')
const loading = ref(false)
const submitting = ref(false)
const success = ref('')
const error = ref('')

const myTeam = computed(() => teams.value.find(team => team.id === user.value?.teamId))
const isLeader = computed(() => !!user.value && myTeam.value?.leaderId === user.value.id)
const loadFailed = ref(false)

watch(() => isLeader.value ? myTeam.value?.id : undefined, async (teamId, _, onCleanup) => {
  title.value = authors.value = description.value = download.value = cover.value = screenshots.value = ''
  success.value = error.value = ''
  loadFailed.value = false
  loading.value = !!teamId
  if (!teamId) return
  let current = true
  onCleanup(() => { current = false })
  try {
    const { data, error: dbError } = await supabase.rpc('get_my_game_jam_work', { p_team_id: teamId })
    if (!current) return
    if (dbError) throw dbError
    const work = data as ShowcaseProject | null
    if (work) {
      title.value = work.title
      authors.value = work.authors
      description.value = work.description
      download.value = work.download_url
      cover.value = work.cover_url ?? ''
      screenshots.value = work.screenshots.join('\n')
    }
  } catch {
    if (current) loadFailed.value = true
  } finally {
    if (current) loading.value = false
  }
}, { immediate: true })

async function submit() {
  const team = myTeam.value
  if (!team || !isLeader.value || loading.value || loadFailed.value || submitting.value) return
  error.value = success.value = ''
  const downloadUrl = httpUrl(download.value.trim())
  const coverInput = cover.value.trim()
  const coverUrl = httpUrl(coverInput)
  const images = screenshots.value.split(/\r?\n/).map(value => value.trim()).filter(Boolean).map(httpUrl)
  if (!title.value.trim() || !authors.value.trim() || !description.value.trim() || !downloadUrl ||
      (coverInput && !coverUrl) || images.length === 0 || images.some(value => !value)) {
    error.value = '请填写游戏名称、作者、介绍、有效的下载链接，以及至少一个截图链接。封面链接可选。'
    return
  }

  submitting.value = true
  try {
    const { error: dbError } = await supabase.rpc('save_game_jam_work', {
      p_team_id: team.id,
      p_title: title.value.trim(),
      p_description: description.value.trim(),
      p_authors: authors.value.trim(),
      p_download_url: downloadUrl,
      p_cover_url: coverUrl ?? null,
      p_screenshots: images,
    })
    if (dbError) {
      error.value = dbError.details === 'submissions_closed' ? '作品提交已截止。' : '保存失败，请稍后重试。'
      return
    }
    success.value = '作品已保存。'
  } catch {
    error.value = '保存失败，请稍后重试。'
  } finally {
    submitting.value = false
  }
}

const inputClass = 'mt-2 w-full px-4 py-2.5 bg-input-bg border border-input-border text-text-primary placeholder-text-muted text-sm focus:border-accent focus:outline-none'
</script>

<template>
  <div class="min-h-screen bg-bg-primary flex flex-col items-center py-24 px-4">
    <div class="w-full max-w-lg">
      <router-link to="/" class="inline-flex items-center gap-2 text-text-tertiary hover:text-text-primary transition-colors mb-8">
        <svg class="w-4 h-4" fill="none" viewBox="0 0 24 24" stroke="currentColor" stroke-width="2"><path stroke-linecap="round" stroke-linejoin="round" d="M15 19l-7-7 7-7" /></svg>
        返回首页
      </router-link>

      <h1 class="text-3xl font-bold text-text-primary mb-2">提交作品</h1>
      <p class="text-sm text-text-secondary mb-8">队长可提交游戏信息。展区开放后，公开作品将显示在展区。</p>

      <template v-if="!isLoggedIn && !teamsLoading">
        <div class="p-6 bg-bg-secondary border border-border text-center">
          <p class="text-text-secondary mb-4">请登录后提交作品。</p>
          <button type="button" class="px-4 py-2 bg-btn-bg text-btn-text" @click="promptAuth('login')">登录</button>
        </div>
      </template>

      <template v-else-if="teamsLoading">
        <div class="p-6 bg-bg-secondary border border-border text-center">
          <p class="text-text-secondary">正在加载队伍…</p>
        </div>
      </template>

      <template v-else-if="!myTeam">
        <div class="p-6 bg-bg-secondary border border-border text-center">
          <p class="text-text-secondary">请先加入或创建队伍。</p>
          <RouterLink to="/#teams" class="inline-block mt-4 px-6 py-2 bg-btn-bg text-btn-text text-sm font-bold hover:bg-btn-hover transition-colors">查看队伍</RouterLink>
        </div>
      </template>

      <template v-else-if="!isLeader">
        <div class="p-6 bg-bg-secondary border border-border text-center">
          <p class="text-text-secondary">请由队长提交作品。</p>
        </div>
      </template>

      <template v-else>
        <form class="p-6 bg-bg-secondary border border-border space-y-5" @submit.prevent="submit">
          <div class="flex items-center justify-between gap-3">
            <p class="text-lg font-bold text-text-primary">{{ myTeam.name }}</p>
            <RouterLink to="/projects" class="text-sm text-text-secondary underline">查看展区</RouterLink>
          </div>
          <fieldset :disabled="loading || loadFailed || submitting" class="space-y-4 disabled:opacity-60">
            <label class="block text-sm text-text-primary">
              游戏名称
              <input v-model="title" required maxlength="80" :class="inputClass" />
            </label>
            <label class="block text-sm text-text-primary">
              作者
              <input v-model="authors" required maxlength="200" :class="inputClass" />
            </label>
            <label class="block text-sm text-text-primary">
              游戏介绍
              <textarea v-model="description" required rows="5" maxlength="3000" :class="inputClass" />
            </label>
            <label class="block text-sm text-text-primary">
              下载链接
              <input v-model="download" required type="url" placeholder="https://…" :class="inputClass" />
            </label>
            <label class="block text-sm text-text-primary">
              封面链接 <span class="text-text-secondary">（选填）</span>
              <input v-model="cover" type="url" placeholder="留空时使用第一张截图" :class="inputClass" />
            </label>
            <label class="block text-sm text-text-primary">
              截图链接
              <textarea v-model="screenshots" required rows="3" placeholder="每行一个图片链接" :class="inputClass" />
            </label>
          </fieldset>
          <p v-if="loading" role="status" class="text-sm text-text-secondary">正在读取已提交的作品…</p>
          <p v-if="loadFailed" role="alert" class="text-sm text-red-400">无法读取已提交的作品，请刷新后重试。</p>
          <p v-if="error" role="alert" class="text-sm text-red-400">{{ error }}</p>
          <p v-if="success" role="status" class="text-sm text-emerald-400">{{ success }}</p>
          <button :disabled="loading || loadFailed || submitting"
            class="w-full py-3 bg-btn-bg text-btn-text text-sm font-semibold hover:bg-btn-hover disabled:opacity-50 transition-colors">
            {{ submitting ? '保存中…' : '保存作品' }}
          </button>
        </form>
      </template>
    </div>
  </div>
</template>
