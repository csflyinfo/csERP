<script setup>
/**
 * 本地 /uploads 经 JwtAuthFilter，不能直接交给 <img>；用当前 ERP Bearer
 * 取 Blob 后预览。MinIO/CDN 绝对地址保持直链，不向外部主机发送 ERP 令牌。
 */
import { onBeforeUnmount, ref, watch } from 'vue'
import { getBlob } from '../api/client.js'

const props = defineProps({
  src: { type: String, default: '' },
  alt: { type: String, default: '业务照片' },
})

const resolvedUrl = ref('')
const loading = ref(false)
const failed = ref(false)
let objectUrl = ''
let generation = 0

function releaseObjectUrl() {
  if (objectUrl) URL.revokeObjectURL(objectUrl)
  objectUrl = ''
}

function safeUrl(value) {
  const v = String(value || '').trim()
  const lower = v.toLowerCase()
  if (lower.startsWith('/uploads/') || lower.startsWith('/api/uploads/')
      || lower.startsWith('http://') || lower.startsWith('https://')) return v
  return ''
}

async function load(value) {
  const current = ++generation
  releaseObjectUrl()
  resolvedUrl.value = ''
  failed.value = false
  const url = safeUrl(value)
  if (!url) {
    loading.value = false
    return
  }
  if (!url.startsWith('/')) {
    resolvedUrl.value = url
    loading.value = false
    return
  }

  loading.value = true
  try {
    // client.getBlob 自动补 /api；已经带 context-path 的旧数据需去掉重复前缀。
    const path = url.startsWith('/api/') ? url.slice(4) : url
    const blob = await getBlob(path)
    if (current !== generation) return
    objectUrl = URL.createObjectURL(blob)
    resolvedUrl.value = objectUrl
  } catch {
    if (current === generation) failed.value = true
  } finally {
    if (current === generation) loading.value = false
  }
}

watch(() => props.src, load, { immediate: true })
onBeforeUnmount(() => {
  generation++
  releaseObjectUrl()
})
</script>

<template>
  <a
    class="authenticated-asset"
    :href="resolvedUrl || undefined"
    :target="resolvedUrl ? '_blank' : undefined"
    rel="noopener noreferrer"
    @click="!resolvedUrl && $event.preventDefault()"
  >
    <img v-if="resolvedUrl" :src="resolvedUrl" :alt="alt" />
    <span v-else class="asset-state">{{ loading ? '照片加载中…' : failed ? '照片加载失败' : '未上传照片' }}</span>
  </a>
</template>

<style scoped>
.authenticated-asset { display: block; overflow: hidden; }
.authenticated-asset img { display: block; width: 100%; height: 100%; object-fit: cover; }
.asset-state { display: flex; align-items: center; justify-content: center; min-height: 88px; color: #999; font-size: 12px; }
</style>
