<script setup lang="ts">
import { provideI18n } from './composables/useI18n'
import { provideAuth } from './composables/useAuth'
import { provideTheme } from './composables/useTheme'
import AppHeader from './components/layout/AppHeader.vue'
import AppFooter from './components/layout/AppFooter.vue'
import InteractiveEffects from './components/effects/InteractiveEffects.vue'
import AnnouncementBanner from './components/effects/AnnouncementBanner.vue'
import SectionNav from './components/effects/SectionNav.vue'
import RulesPage from './pages/RulesPage.vue'
import { computed, onMounted, onUnmounted } from 'vue'
import { useRoute } from 'vue-router'
import { refreshGameJamWindow } from './composables/useGameJam'

provideI18n()
provideAuth()
provideTheme()

const route = useRoute()
const currentPath = computed(() => route.path)
let scheduleTimer: number
onMounted(() => {
  refreshGameJamWindow()
  scheduleTimer = window.setInterval(refreshGameJamWindow, 15000)
})
onUnmounted(() => window.clearInterval(scheduleTimer))
</script>

<template>
  <AppHeader />
  <AnnouncementBanner />
  <RulesPage v-if="currentPath === '/rules'" />
  <router-view v-else />
  <AppFooter />
  <InteractiveEffects />
  <SectionNav />
</template>
