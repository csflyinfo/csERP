<script setup>
/**
 * 业务员现金交账（PC 财务端独立页面，PRD-38 配套）。
 *
 * 接口（见 api/sales-handover.js）：
 *   POST /finance/sales-handover/page     列表
 *   POST /finance/sales-handover/detail   详情（金额 + 收款明细 + 逐笔 AR 分配 + 状态历史）
 *   POST /finance/sales-handover/confirm  确认交账（仅无差异待确认；同事务核销 + 资金/客户流水 + 解锁）
 *   POST /finance/sales-handover/reject   驳回交账（原因必填；只释放交账占用，不解除应收锁）
 *
 * 权限：fin.sales_handover.view 查看、fin.sales_handover.audit 确认、fin.sales_handover.reject 驳回。
 * 状态：PENDING_CONFIRM(待财务确认) / APPROVED(已确认) / REJECTED(已驳回)；有差异单禁止确认（后端亦拦截）。
 */
import { ref, onMounted } from 'vue'
import QueryBar from '../../components/QueryBar.vue'
import ProTable from '../../components/ProTable.vue'
import {
  salesHandoverPage,
  salesHandoverDetail,
  salesHandoverConfirm,
  salesHandoverReject,
} from '../../api/sales-handover.js'

const PERM_CONFIRM = 'fin.sales_handover.audit'
const PERM_REJECT = 'fin.sales_handover.reject'

const loading = ref(false)
const tableRows = ref([])
const pageNo = ref(1)
const pageSize = ref(20)
const total = ref(0)
const queryFilters = ref({})
const feedback = ref('')

// 详情抽屉
const detailOpen = ref(false)
const detailLoading = ref(false)
const detail = ref({ receipts: [], history: [] })

// 确认交账对话框
const confirmOpen = ref(false)
const confirmNo = ref('')
const confirmSubmitting = ref(false)

// 驳回对话框
const rejectOpen = ref(false)
const rejectNo = ref('')
const rejectReason = ref('')
const rejectSubmitting = ref(false)

const statusOptions = [
  { value: 'PENDING_CONFIRM', label: '待确认' },
  { value: 'APPROVED', label: '已确认' },
  { value: 'REJECTED', label: '已驳回' },
  { value: 'DIFFERENCE', label: '有差异' },
]

const statusMap = {
  PENDING_CONFIRM: { text: '待确认', cls: 'tag-orange' },
  APPROVED: { text: '已确认', cls: 'tag-green' },
  REJECTED: { text: '已驳回', cls: 'tag-red' },
}

// 收款单财务审核状态（fin_receipt_bill.status）
const auditStatusMap = {
  PENDING: '待审核',
  APPROVED: '已审核',
  VOID: '已作废',
}

// 状态历史动作文案
const actionMap = {
  SUBMIT: '提交交账',
  CONFIRM: '确认交账',
  REJECT: '驳回交账',
}

const columns = [
  { key: 'c0', title: '交账单号' },
  { key: 'c1', title: '业务员' },
  { key: 'c2', title: '仓库' },
  { key: 'c3', title: '笔数', num: true },
  { key: 'c4', title: '应交金额', num: true },
  { key: 'c5', title: '实缴金额', num: true },
  { key: 'c6', title: '差异', num: true },
  { key: 'c7', title: '状态' },
  { key: 'c8', title: '提交信息' },
  { key: 'c9', title: '确认信息' },
  { key: 'c10', title: '操作' },
]

const queryFields = [
  { label: '关键字', key: 'keyword' },
  { label: '状态', key: 'status', type: 'select', options: statusOptions },
  { label: '业务员编号', key: 'salesmanCode' },
]

function fmtMoney(v) {
  return Number(v || 0).toFixed(2)
}

function fmtDiff(v) {
  const n = Number(v || 0)
  if (n === 0) return '0.00'
  return (n > 0 ? '+' : '') + n.toFixed(2)
}

function diffColor(v) {
  const n = Number(v || 0)
  return n > 0 ? '#d08010' : n < 0 ? '#d33' : '#999'
}

function fmtTime(v) {
  return v == null || v === '' ? '-' : String(v).slice(0, 19)
}

function show(msg, level = 'ok') {
  feedback.value = { level, msg }
  setTimeout(() => (feedback.value = ''), 6000)
}

async function loadList() {
  loading.value = true
  try {
    const data = await salesHandoverPage({
      pageNo: pageNo.value,
      pageSize: pageSize.value,
      filters: queryFilters.value,
    })
    tableRows.value = (data.records || []).map(r => ({
      c0: r.handoverNo,
      c1: `${r.salesmanName || '-'}（${r.salesmanCode || ''}）`,
      c2: r.warehouseName || '-',
      c3: r.receiptCount || 0,
      c4: fmtMoney(r.expectedAmount),
      c5: fmtMoney(r.actualAmount),
      c6: fmtDiff(r.differenceAmount),
      c7: statusMap[r.status]?.text || r.status,
      c8: fmtTime(r.submittedAt),
      c9: r.status === 'APPROVED' ? `${r.confirmedBy || '-'} / ${fmtTime(r.confirmedAt)}`
        : r.status === 'REJECTED' ? (r.rejectReason || '-')
        : '-',
      c10: '操作',
      _raw: r,
    }))
    total.value = data.total || 0
  } catch (e) {
    show('加载失败：' + (e.message || ''), 'error')
  } finally {
    loading.value = false
  }
}

// QueryBar 以显式 key 回传（keyword/status/salesmanCode），直接作为后端 filters
function onQuery(filters) {
  queryFilters.value = { ...filters }
  pageNo.value = 1
  loadList()
}

function onReset() {
  queryFilters.value = {}
  pageNo.value = 1
  loadList()
}

function onPageChange(p) {
  pageNo.value = p
  loadList()
}

function onPageSizeChange(s) {
  pageSize.value = s
  pageNo.value = 1
  loadList()
}

async function viewDetail(row) {
  detailOpen.value = true
  detailLoading.value = true
  detail.value = { receipts: [], history: [] }
  try {
    detail.value = await salesHandoverDetail(row._raw.handoverNo)
  } catch (e) {
    show('加载详情失败：' + (e.message || ''), 'error')
  } finally {
    detailLoading.value = false
  }
}

/** 确认/驳回成功后刷新列表；详情抽屉开着则同步重载详情。 */
async function refreshAfterAction() {
  loadList()
  if (detailOpen.value && detail.value.handoverNo) {
    try {
      detail.value = await salesHandoverDetail(detail.value.handoverNo)
    } catch (e) {
      // 详情重载失败不阻塞列表刷新，错误信息已由 toast 呈现
      show('刷新详情失败：' + (e.message || ''), 'error')
    }
  }
}

function openConfirm(row) {
  confirmNo.value = row._raw.handoverNo
  confirmOpen.value = true
}

async function submitConfirm() {
  confirmSubmitting.value = true
  try {
    const updated = await salesHandoverConfirm(confirmNo.value)
    show(`交账单 ${confirmNo.value} 已确认，自动审核核销 ${updated?.receipts?.length ?? 0} 笔现金收款，并写入资金/客户流水`)
    confirmOpen.value = false
    await refreshAfterAction()
  } catch (e) {
    show('确认失败：' + (e.message || ''), 'error')
  } finally {
    confirmSubmitting.value = false
  }
}

function openReject(row) {
  rejectNo.value = row._raw.handoverNo
  rejectReason.value = ''
  rejectOpen.value = true
}

async function submitReject() {
  if (!rejectReason.value.trim()) {
    show('请填写驳回原因', 'warn')
    return
  }
  rejectSubmitting.value = true
  try {
    await salesHandoverReject(rejectNo.value, rejectReason.value.trim())
    show(`交账单 ${rejectNo.value} 已驳回，收款单已释放可重新交账`)
    rejectOpen.value = false
    await refreshAfterAction()
  } catch (e) {
    show('驳回失败：' + (e.message || ''), 'error')
  } finally {
    rejectSubmitting.value = false
  }
}

function historyFromText(s) {
  if (!s) return '-'
  return statusMap[s]?.text || s
}

onMounted(loadList)
</script>

<template>
  <div class="module-body">
    <div class="page-ops">
      <b class="page-title">业务员现金交账</b>
      <span class="muted">业务员移动端提交的现金交账，由财务确认（自动核销）或驳回。</span>
      <span style="flex:1"></span>
      <button class="btn" @click="loadList">刷新</button>
    </div>

    <QueryBar :fields="queryFields" :max-visible="queryFields.length" @query="onQuery" @reset="onReset" />

    <ProTable
      title="现金交账列表"
      :columns="columns"
      :rows="tableRows"
      :loading="loading"
      :page-no="pageNo"
      :page-size="pageSize"
      :total="total"
      @page-change="onPageChange"
      @page-size-change="onPageSizeChange"
    >
      <template #c6="{ row }">
        <span :style="{ color: diffColor(row._raw.differenceAmount), fontWeight: row._raw.hasDifference ? 700 : 400 }">
          {{ row.c6 }}
        </span>
      </template>
      <template #c7="{ row }">
        <span :class="['tag', statusMap[row._raw.status]?.cls || 'tag-gray']">{{ row.c7 }}</span>
      </template>
      <template #c10="{ row }">
        <button class="lk" @click="viewDetail(row)">详情</button>
        <button v-if="row._raw.status === 'PENDING_CONFIRM' && !row._raw.hasDifference"
                class="lk" v-permission="PERM_CONFIRM" @click="openConfirm(row)">确认交账</button>
        <button v-if="row._raw.status === 'PENDING_CONFIRM'"
                class="lk danger" v-permission="PERM_REJECT" @click="openReject(row)">驳回</button>
      </template>
    </ProTable>

    <!-- 详情抽屉 -->
    <div v-if="detailOpen" class="drawer-overlay" @click.self="detailOpen = false">
      <div class="drawer-lite">
        <div class="modal-lite-box">
          <div class="modal-lite-head">
            <b>现金交账详情 · {{ detail.handoverNo || '' }}</b>
            <button class="lk" @click="detailOpen = false">关闭</button>
          </div>
          <div class="modal-lite-body">
            <div v-if="detailLoading" class="tips-inline"><span>正在加载...</span></div>
            <template v-else>
              <!-- 金额卡 -->
              <div class="section-block">
                <div class="amount-cards">
                  <div class="amount-card">
                    <span>应交金额</span>
                    <b>¥ {{ fmtMoney(detail.expectedAmount) }}</b>
                    <small>共 {{ detail.receiptCount || 0 }} 笔收款</small>
                  </div>
                  <div class="amount-card">
                    <span>实缴金额</span>
                    <b>¥ {{ fmtMoney(detail.actualAmount) }}</b>
                    <small>业务员实缴现金</small>
                  </div>
                  <div class="amount-card" :class="{ diff: detail.hasDifference }">
                    <span>差异金额</span>
                    <b :style="{ color: diffColor(detail.differenceAmount) }">¥ {{ fmtDiff(detail.differenceAmount) }}</b>
                    <small>{{ detail.hasDifference ? '存在差异，不可自动确认' : '无差异' }}</small>
                  </div>
                </div>
                <div v-if="detail.hasDifference" class="warn-line">
                  实缴与应交存在差异，不能自动核销确认；请驳回后由业务员重新交账。
                </div>
              </div>

              <!-- 基本信息 -->
              <div class="section-block">
                <div class="grid4">
                  <div class="field"><label>业务员</label><input :value="detail.salesmanName + '（' + (detail.salesmanCode || '') + '）'" readonly /></div>
                  <div class="field"><label>仓库</label><input :value="detail.warehouseName || '-'" readonly /></div>
                  <div class="field"><label>状态</label><input :value="statusMap[detail.status]?.text || detail.status" readonly /></div>
                  <div class="field"><label>提交时间</label><input :value="fmtTime(detail.submittedAt)" readonly /></div>
                  <div class="field"><label>确认人</label><input :value="detail.confirmedBy || '-'" readonly /></div>
                  <div class="field"><label>确认时间</label><input :value="fmtTime(detail.confirmedAt)" readonly /></div>
                  <div v-if="detail.rejectReason" class="field"><label>驳回原因</label><input :value="detail.rejectReason" readonly /></div>
                  <div v-if="detail.remark" class="field"><label>交账备注</label><input :value="detail.remark" readonly /></div>
                </div>
              </div>

              <!-- 收款明细（含逐笔 AR 分配） -->
              <div class="section-block">
                <div class="tablebox">
                  <div class="toolbar"><b>收款明细（{{ detail.receipts?.length || 0 }} 条）</b></div>
                  <div class="scroll">
                    <table>
                      <thead>
                        <tr>
                          <th>收款单号</th><th>客户</th><th class="num">金额</th>
                          <th>交账状态</th><th>审核状态</th><th>资金账户</th>
                          <th>账号</th><th>备注</th><th>登记时间</th><th>AR 分配</th>
                        </tr>
                      </thead>
                      <tbody>
                        <tr v-for="r in detail.receipts" :key="r.receiptId">
                          <td>{{ r.receiptNo }}</td>
                          <td>{{ r.customerName }}</td>
                          <td class="num">¥ {{ fmtMoney(r.amount) }}</td>
                          <td><span class="tag tag-blue">{{ r.statusText || '-' }}</span></td>
                          <td>{{ auditStatusMap[r.auditStatus] || r.auditStatus || '-' }}</td>
                          <td>{{ r.fundAccountName || '-' }}</td>
                          <td>{{ r.accountName || '-' }}{{ r.accountNo ? ' / ' + r.accountNo : '' }}</td>
                          <td class="detail-cell">{{ r.remark || '-' }}</td>
                          <td>{{ fmtTime(r.createdAt) }}</td>
                          <td>
                            <div v-for="a in r.allocations || []" :key="a.arNo" class="alloc-line">
                              <span class="muted">{{ a.sourceBill || '-' }}</span>
                              <span>{{ a.arNo }}</span>
                              <b class="num">¥ {{ fmtMoney(a.allocatedAmount) }}</b>
                            </div>
                            <span v-if="!(r.allocations || []).length" class="muted">—</span>
                          </td>
                        </tr>
                        <tr v-if="!(detail.receipts || []).length">
                          <td colspan="10" class="empty">暂无收款明细</td>
                        </tr>
                      </tbody>
                    </table>
                  </div>
                </div>
              </div>

              <!-- 状态历史 -->
              <div class="section-block">
                <div class="tablebox">
                  <div class="toolbar"><b>状态历史（{{ detail.history?.length || 0 }} 条）</b></div>
                  <div class="scroll">
                    <table>
                      <thead>
                        <tr><th>动作</th><th>从状态</th><th>到状态</th><th>操作人</th><th>备注</th><th>时间</th></tr>
                      </thead>
                      <tbody>
                        <tr v-for="(h, hi) in detail.history || []" :key="hi">
                          <td>{{ actionMap[h.action] || h.action }}</td>
                          <td>{{ historyFromText(h.fromStatus) }}</td>
                          <td>{{ historyFromText(h.toStatus) }}</td>
                          <td>{{ h.operatorName || '-' }}</td>
                          <td class="detail-cell">{{ h.remark || '-' }}</td>
                          <td>{{ fmtTime(h.createdAt) }}</td>
                        </tr>
                        <tr v-if="!(detail.history || []).length">
                          <td colspan="6" class="empty">暂无历史记录</td>
                        </tr>
                      </tbody>
                    </table>
                  </div>
                </div>
              </div>
            </template>
          </div>
          <div class="modal-lite-foot">
            <span class="muted" style="flex:1">
              <template v-if="detail.status === 'PENDING_CONFIRM'">
                待确认交账单：{{ detail.hasDifference ? '有差异，仅可驳回。' : '无差异，可确认交账或驳回。' }}
              </template>
              <template v-else>该交账已完成确认/驳回，不可重复操作。</template>
            </span>
            <button class="btn" @click="detailOpen = false">关闭</button>
            <button v-if="detail.status === 'PENDING_CONFIRM'" class="btn danger" v-permission="PERM_REJECT"
                    @click="openReject({ _raw: detail })">驳回</button>
            <button v-if="detail.status === 'PENDING_CONFIRM' && !detail.hasDifference"
                    class="btn primary" v-permission="PERM_CONFIRM"
                    @click="openConfirm({ _raw: detail })">确认交账</button>
          </div>
        </div>
      </div>
    </div>

    <!-- 确认交账对话框 -->
    <div v-if="confirmOpen" class="modal-lite" @click.self="confirmOpen = false">
      <div class="modal-lite-box confirm-box">
        <div class="modal-lite-head"><b>确认交账</b><button class="lk" @click="confirmOpen = false">关闭</button></div>
        <div class="modal-lite-body">
          <p>确认交账 <b>{{ confirmNo }}</b>？</p>
          <div class="warn-box">
            确认后将<b>自动审核并核销</b>本单全部现金收款，写入<b>资金流水与客户账户流水</b>，
            并解锁对应应收占用。<b>该操作不可撤销</b>，请先核对实缴金额与收款明细。
          </div>
        </div>
        <div class="modal-lite-foot">
          <button class="btn" @click="confirmOpen = false">取消</button>
          <button class="btn primary" :disabled="confirmSubmitting" @click="submitConfirm">
            {{ confirmSubmitting ? '确认中...' : '确认交账' }}
          </button>
        </div>
      </div>
    </div>

    <!-- 驳回对话框 -->
    <div v-if="rejectOpen" class="modal-lite" @click.self="rejectOpen = false">
      <div class="modal-lite-box confirm-box">
        <div class="modal-lite-head"><b>驳回交账</b><button class="lk" @click="rejectOpen = false">关闭</button></div>
        <div class="modal-lite-body">
          <p>驳回交账单 <b>{{ rejectNo }}</b>？驳回后收款单释放，业务员可修改金额后重新交账。</p>
          <textarea v-model="rejectReason" class="textarea" rows="4" maxlength="500"
                    placeholder="请填写驳回原因（必填，≤500 字）"></textarea>
        </div>
        <div class="modal-lite-foot">
          <button class="btn" @click="rejectOpen = false">取消</button>
          <button class="btn danger" :disabled="rejectSubmitting" @click="submitReject">
            {{ rejectSubmitting ? '驳回中...' : '确认驳回' }}
          </button>
        </div>
      </div>
    </div>

    <div v-if="feedback" :class="['toast-inline', feedback.level]">{{ feedback.msg }}</div>
  </div>
</template>

<style scoped>
.page-title { font-size: 16px; font-weight: 800; }
.muted { color: #888; font-size: 12px; }
.toast-inline.ok { color: #2f8f46; }
.toast-inline.warn { color: #b88230; background: #fdf6ec; }
.toast-inline.error { color: #c45656; background: #fef0f0; }
.lk { color: #1d6fd1; cursor: pointer; background: none; border: none; font-size: 13px; padding: 0 4px; }
.lk.danger { color: #d33; }
.tag { display: inline-block; padding: 1px 8px; border-radius: 10px; font-size: 12px; }
.tag-green { background: #e8f8ee; color: #1a9e54; }
.tag-gray { background: #f0f0f0; color: #888; }
.tag-red { background: #fdeaea; color: #d33; }
.tag-orange { background: #fdf2e3; color: #d08010; }
.tag-blue { background: #e8f1fd; color: #1d6fd1; }
.num { text-align: right; font-variant-numeric: tabular-nums; }
.empty { text-align: center; color: #999; padding: 14px; }
.detail-cell { max-width: 220px; font-size: 12px; color: #555; }

/* 金额卡 */
.amount-cards { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px; }
.amount-card {
  background: #fafbfc; border: 1px solid var(--line, #e5eaf2); border-radius: 10px;
  padding: 12px 14px; text-align: center;
}
.amount-card span { display: block; color: #888; font-size: 12px; margin-bottom: 6px; }
.amount-card b { font-size: 18px; color: #174b7d; }
.amount-card small { display: block; color: #98a2b3; font-size: 11px; margin-top: 6px; }
.amount-card.diff { border-color: #f3c67c; background: #fdf6ea; }
.amount-card.diff b { color: #d08010; }
.warn-line {
  margin-top: 8px; padding: 8px 12px; font-size: 12px; color: #b07010;
  background: #fdf6ea; border: 1px solid #f3d9a8; border-radius: 6px;
}

/* 收款明细 AR 分配 */
.alloc-line { display: flex; gap: 8px; align-items: baseline; font-size: 12px; white-space: nowrap; }
.alloc-line .num { min-width: 90px; }

/* 对话框 */
.confirm-box { width: min(480px, 92vw); }
.confirm-box p { margin: 0 0 12px; font-size: 14px; color: #333; }
.confirm-box .warn-box {
  padding: 10px 12px; font-size: 13px; line-height: 1.8; color: #8a5a00;
  background: #fdf6ea; border: 1px solid #f3d9a8; border-radius: 8px;
}
.confirm-box .textarea {
  width: 100%; box-sizing: border-box; padding: 8px; border: 1px solid #d9d9d9;
  border-radius: 6px; font-size: 13px; resize: vertical; font-family: inherit;
}
</style>
