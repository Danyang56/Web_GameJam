<script setup lang="ts">
import { useI18n } from '../../composables/useI18n'

const { t } = useI18n()
</script>

<template>
  <footer class="bg-bg-primary border-t border-border-subtle py-12">
    <div class="max-w-7xl mx-auto px-6">
      <div class="flex flex-col md:flex-row justify-between items-center gap-6">
        <div class="text-text-secondary text-sm">
          {{ t('footer.copyright') }}
        </div>
        <div class="flex items-center gap-6">
          <router-link to="/rules" class="text-text-secondary hover:text-accent transition-colors text-sm font-semibold">
            {{ t('nav.rules') }}
          </router-link>
          <router-link to="/#teams" class="text-text-secondary hover:text-accent transition-colors text-sm font-semibold">
            {{ t('footer.register') }}
          </router-link>
        </div>
      </div>
    </div>
  </footer>
</template>
