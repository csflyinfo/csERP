<script setup>
/**
 * 应收结算锁巡检（PC 财务端独立页面，管理通APP一期 §5.6 一致性兜底）。
 *
 * 接口（见 api/sales-lock.js）：
 *   POST /finance/sales-lock/inspect  双向巡检（body: { type?, keyword? }）
 *   POST /finance/sales-lock/unlock   强制解锁（body: { arNos: [...], reason }）
 *
 * 权限：fin.sales_lock.view 查看、fin.sales_lock.unlock 强制解锁。
 * 仅锁主已失效的锁侧异常显示「解锁」入口；锁主仍是有效待处理收款单的异常
 * （应收已关闭仍带锁 / 锁主与分配快照不一致 / 收款侧三类）由服务端拒绝，
 * 页面也不显示解锁按钮——这类问题应通过撤销收款或走正常确认流程解决。
 * 金额字段 amount / unreceivedAmount 已按 VIEW_FUND_FLOW / VIEW_AR_BALANCE 脱敏。
 */
import { ref, onMounted } from 'vue'
import QueryBar from '../../components/QueryBar.vue'
import ProTable from '../../components/ProTable.vue'
import { salesLockInspect, salesLockUnlock } from '../../api/sales-lock.js'

const loading = ref(false)
const tableRows = ref([])
const summary = ref({ total: 0, byType: {} })
const scanned = ref({ settlingArs: 0, pendingReceipts: 0 })
const queryFilters = ref({})
const feedback = ref('')

// 解锁对话框
const unlockOpen = ref(false)
const unlockArNo = ref('')
const unlockOwner = ref('')
const unlockReason = ref('')
const unlockSubmitting = ref(false)

const typeOptions = [
  { value: 'ALL', label: '全部异常' },
  { value: 'LOCK_RECEIPT_NO_EMPTY', label: '结算锁缺来源单号' },
  { value: 'LOCK_RECEIPT_NOT_FOUND', label: '锁主收款单不存在' },
  { value: 'LOCK_RECEIPT_NOT_SALES_APP', label: '锁主非业务员端' },
  { value: 'LOCK_RECEIPT_AUDITED', label: '锁主已审核/已撤销' },
  { value: 'LOCK_RECEIPT_NOT_PENDING', label: '锁主非有效待处理' },
  { value: 'LOCK_AR_CLOSED', label: '应收已关闭仍带锁' },
  { value: 'LOCK_ALLOCATION_MISMATCH', label: '锁主与分配快照不一致' },
  { value: 'ALLOC_AR_MISSING', label: '分配应收不存在' },
  { value: 'ALLOC_LOCK_MISSING', label: '应收未被本单锁定' },
  { value: 'ALLOC_LOCK_TAKEN', label: '应收被其他单占用' },
]

const typeTagClass = (t) => {
  if (['LOCK_AR_CLOSED', 'LOCK_ALLOCATION_MISMATCH', 'ALLOC_AR_MISSING',
       'ALLOC_LOCK_MISSING', 'ALLOC_LOCK_TAKEN'].includes(t)) return 'tag-orange'
  return 'tag-red'
}

const columns = [
  { key: 'c0', title: '异常类型' },
  { key: 'c1', title: '应收单号' },
  { key: 'c2', title: '锁主收款单' },
  { key: 'c3', title: '原业务单号' },
  { key: 'c4', title: '客户' },
  { key: 'c5', title: '业务员' },
  { key: 'c6', title: '仓库' },
  { key: 'c7', title: '收款方式' },
  { key: 'c8', title: '金额', num: true },
  { key: 'c9', title: '问题说明' },
  { key: 'c10', title: '处理建议' },
  { key: 'c11', title: '操作' },
]

const queryFields = [
  { label: '类型', key: 'type', type: 'select', options: typeOptions },
  { label: '关键字', key: 'keyword' },
]

function fmtMoney(v) {
  return Number(v || 0).toFixed(2)
}

function show(msg, level = 'ok') {
  feedback.value = { level, msg }
  setTimeout(() => (feedback.value = ''), 6000)
}

async function loadInspection() {
  loading.value = true
  try {
    const data = await salesLockInspect(queryFilters.value)
    summary.value = data.summary || { total: 0, byType: {} }
    scanned.value = { settlingArs: data.scannedSettlingArs || 0, pendingReceipts: data.scannedPendingReceipts || 0 }
    tableRows.value = (data.records || []).map(r => ({
      c0: r.typeText || r.type,
      c1: r.arNo,
      c2: r.receiptNo || '-',
      c3: r.sourceBill || '-',
      c4: r.customerName || '-',
      c5: r.salesmanName ? `${r.salesmanName}（${r.salesmanCode || ''}）` : '-',
      c6: r.warehouseName || '-',
      c7: r.paymentMethod || '-',
      c8: fmtMoney(r.amount != null ? r.amount : r.unreceivedAmount),
      c9: r.description || '-',
      c10: r.suggestion || '-',
      c11: '操作',
      _raw: r,
    }))
  } catch (e) {
    show('巡检失败：' + (e.message || ''), 'error')
  } finally {
    loading.value = false
  }
}

function onQuery(filters) {
  queryFilters.value = { ...filters }
  loadInspection()
}

function onReset() {
  queryFilters.value = {}
  loadInspection()
}

function openUnlock(row) {
  unlockArNo.value = row._raw.arNo
  unlockOwner.value = row._raw.receiptNo || '无'
  unlockReason.value = ''
  unlockOpen.value = true
}

async function submitUnlock() {
  if (!unlockReason.value.trim()) {
    show('请填写解锁原因', 'warn')
    return
  }
  if (unlockReason.value.trim().length > 500) {
    show('解锁原因不能超过 500 字', 'warn')
    return
  }
  unlockSubmitting.value = true
  try {
    const result = await salesLockUnlock([unlockArNo.value], unlockReason.value.trim())
    show(`应收单 ${unlockArNo.value} 强制解锁完成：本次解锁 ${result?.unlockedCount ?? 0} 笔，`
      + `其余 ${result?.alreadyNormalCount ?? 0} 笔本就不在结算中（已写入解锁审计与操作日志）`)
    unlockOpen.value = false
    await loadInspection()
  } catch (e) {
    show('强制解锁失败：' + (e.message || ''), 'error')
  } finally {
    unlockSubmitting.value = false
  }
}

onMounted(loadInspection)
</script>

<template>
  <div class="module-body">
    <div class="page-ops lock-page-ops">
      <b class="page-title">应收结算锁巡检</b>
      <span class="muted">双向巡检业务员端应收结算锁一致性；锁主已失效的异常可由财务强制解锁（独立授权 + 原因必填 + 审计留痕）。</span>
      <span class="page-spacer"></span>
      <button class="btn" @click="loadInspection">刷新</button>
    </div>

    <QueryBar :fields="queryFields" :max-visible="queryFields.length" @query="onQuery" @reset="onReset" />

    <div v-if="feedback" :class="['toast-inline', feedback.level]" role="status">{{ feedback.msg }}</div>

    <!-- 汇总卡 -->
    <div class="amount-cards" style="margin-bottom:12px">
      <div class="amount-card">
        <span>异常总数</span>
        <b style="color:#d33">{{ summary.total }}</b>
      </div>
      <div class="amount-card">
        <span>可强制解锁</span>
        <b>{{ tableRows.filter(r => r._raw?.unlockable).length }}</b>
      </div>
      <div class="amount-card">
        <span>扫描结算锁应收</span>
        <b>{{ scanned.settlingArs }}</b>
      </div>
      <div class="amount-card">
        <span>扫描待处理收款</span>
        <b>{{ scanned.pendingReceipts }}</b>
      </div>
    </div>

    <ProTable title="结算锁异常明细" :columns="columns" :rows="tableRows" :loading="loading">
      <template #c0="{ row }">
        <span :class="['tag', typeTagClass(row._raw.type)]">{{ row.c0 }}</span>
      </template>
      <template #c8="{ row }">
        <span class="num">{{ row.c8 }}</span>
      </template>
      <template #c9="{ row }">
        <span :title="row.c9" style="display:inline-block;max-width:260px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{{ row.c9 }}</span>
      </template>
      <template #c10="{ row }">
        <span :title="row.c10" style="display:inline-block;max-width:240px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap">{{ row.c10 }}</span>
      </template>
      <template #c11="{ row }">
        <button v-if="row._raw?.unlockable" class="lk danger" v-permission="'fin.sales_lock.unlock'" @click="openUnlock(row)">解锁</button>
        <span v-else class="muted">需先撤销收款/正常确认</span>
      </template>
    </ProTable>

    <!-- 强制解锁对话框 -->
    <div v-if="unlockOpen" class="modal-lite" @click.self="unlockOpen = false">
      <div class="modal-lite-box" style="width:min(480px,94vw)">
        <div class="modal-lite-head">
          <b>强制解锁应收结算锁</b>
          <button class="btn" @click="unlockOpen = false">关闭</button>
        </div>
        <div class="modal-lite-body">
          <p>应收单 <b>{{ unlockArNo }}</b>（锁主收款单：{{ unlockOwner }}）当前处于结算中，强制解锁将：</p>
          <div class="warn-line">
            逐笔复核后将其结算锁置为正常、<b>写入解锁审计（前后快照/原因/操作人）与操作日志</b>。
            锁主仍是有效待处理收款单的应收 <b>不能</b> 强制解锁（须先由业务员撤销该收款或走正常确认）。
          </div>
          <div class="fi" style="margin-top:10px">
            <label>解锁原因（必填）</label>
            <textarea v-model="unlockReason" rows="3" maxlength="500"
                      placeholder="请说明锁主失效的核实依据，将写入审计与操作日志" />
          </div>
        </div>
        <div class="modal-lite-foot">
          <button class="btn" @click="unlockOpen = false">取消</button>
          <button class="btn danger" :disabled="unlockSubmitting" @click="submitUnlock">
            {{ unlockSubmitting ? '解锁中...' : '确认强制解锁' }}
          </button>
        </div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.lock-page-ops { justify-content: flex-start; align-items: center; }
.lock-page-ops .muted { flex: 0 1 auto; min-width: 0; overflow-wrap: anywhere; }
.lock-page-ops .page-spacer { flex: 1 1 0; }
.amount-cards { display: grid; grid-template-columns: repeat(4, minmax(0, 1fr)); gap: 10px; }
.amount-card {
  min-width: 0; padding: 12px 14px; text-align: center;
  background: #fafbfc; border: 1px solid var(--line, #e5eaf2); border-radius: 10px;
}
.amount-card span { display: block; margin-bottom: 6px; color: #888; font-size: 12px; }
.amount-card b { display: block; color: #174b7d; font-size: 18px; }
.warn-line {
  margin-top: 8px; padding: 8px 12px; color: #9a5b08; font-size: 12px; line-height: 1.7;
  background: #fff8eb; border: 1px solid #f3d59b; border-radius: 8px;
}
.toast-inline { max-width: calc(100vw - 36px); white-space: normal; overflow-wrap: anywhere; }
.modal-lite textarea { width: 100%; min-width: 0; max-width: 100%; }
@media (max-width: 768px) {
  .amount-cards { grid-template-columns: repeat(2, minmax(0, 1fr)); }
}
@media (max-width: 520px) {
  .lock-page-ops .muted { flex: 1 0 100%; order: 3; }
  .lock-page-ops .page-spacer { display: none; }
  .lock-page-ops > .btn { margin-left: auto; }
  .amount-card { padding: 10px 8px; }
}
</style>
