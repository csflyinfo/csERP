<script setup>
/**
 * 客户审核（原型屏 36 admin-cust-audit）：拓店申请审核 + 客户档案变更审核两个页签。
 *
 * 接口（见 api/sales-admin.js，后端 com.erp.sales.admin）：
 *   POST /sales/admin/customer-apply/page|detail|audit|reject   拓店申请
 *   POST /sales/admin/customer-change/page|detail|approve|reject 档案变更
 *
 * 权限：sales.customer_apply.view 查看；sales.customer_apply.audit 审核通过；
 *       sales.customer_apply.reject 审核驳回。
 *
 * 规则：
 *   - 重复审核以后端为准（原子 PENDING 抢占；alreadyAudited 时展示首次结果，不重复建档），
 *     操作后统一刷新列表与当前详情，无假成功；
 *   - 驳回原因必填（后端亦强制）；
 *   - 档案变更 before/after 按字段对比：多地址/联系人结构化展示；审核期间客户保持
 *     NORMAL 可交易，前端不做任何主档改动，只调后端审核接口；
 *   - 分页上限 200（后端 PageRequest.safePageSize 钳制），本页固定 20 条/页；
 *   - 照片预览只放行真实 URL 协议（/uploads/、/api/uploads/、http、https）；
 *     本地照片经 AuthenticatedAsset 带 JWT 取 Blob，外链不发送 ERP 令牌。
 */
import { ref, onMounted } from 'vue'
import QueryBar from '../../components/QueryBar.vue'
import AuthenticatedAsset from '../../components/AuthenticatedAsset.vue'
import { get } from '../../api/client.js'
import {
  customerApplyPage,
  customerApplyDetail,
  customerApplyAudit,
  customerApplyReject,
  customerChangePage,
  customerChangeDetail,
  customerChangeApprove,
  customerChangeReject,
} from '../../api/sales-admin.js'

const PERM_AUDIT = 'sales.customer_apply.audit'
const PERM_REJECT = 'sales.customer_apply.reject'

// ==================== 通用状态 ====================
const feedback = ref('')
function show(msg, level = 'ok') {
  feedback.value = { level, msg }
  setTimeout(() => (feedback.value = ''), 6000)
}
function fmtTime(v) {
  return v == null || v === '' ? '-' : String(v).slice(0, 19)
}
function regionText(r) {
  const region = [r.province, r.city, r.district].filter(Boolean).join('')
  return (region ? region + ' ' : '') + (r.detailAddress || '')
}
function safeAssetUrl(url) {
  if (!url) return null
  const v = String(url).trim()
  const lower = v.toLowerCase()
  if (lower.startsWith('/uploads/') || lower.startsWith('/api/uploads/')
      || lower.startsWith('http://') || lower.startsWith('https://')) return v
  return null
}

// ==================== 状态字典 ====================
const APPLY_STATUS = {
  PENDING: { text: '待审核', cls: 'tag-orange' },
  APPROVED: { text: '已通过', cls: 'tag-green' },
  REJECTED: { text: '已驳回', cls: 'tag-red' },
}
const CHANGE_STATUS = {
  PENDING: { text: '待审核', cls: 'tag-orange' },
  APPROVED: { text: '已通过', cls: 'tag-green' },
  REJECTED: { text: '已驳回', cls: 'tag-red' },
  CANCELLED: { text: '已撤回', cls: 'tag-gray' },
}

// ==================== 页签 ====================
const tab = ref('apply') // apply 拓店申请 / change 档案变更
const tabs = [
  { key: 'apply', name: '拓店申请' },
  { key: 'change', name: '档案变更' },
]
function switchTab(k) {
  if (tab.value === k) return
  tab.value = k
  if (k === 'apply') {
    applyPageNo.value = 1
    loadApply()
  } else {
    changePageNo.value = 1
    loadChange()
  }
}

// ==================== 拓店申请（apply） ====================
const applyLoading = ref(false)
const applyRows = ref([])
const applyTotal = ref(0)
const applyPageNo = ref(1)
const applyPageSize = 20
const applyFilters = ref({})

const applyQueryFields = [
  {
    label: '状态',
    type: 'select',
    key: 'status',
    options: [
      { value: 'PENDING', label: '待审核' },
      { value: 'APPROVED', label: '已通过' },
      { value: 'REJECTED', label: '已驳回' },
    ],
  },
  { label: '业务员编号', key: 'salesmanCode' },
]

async function loadApply() {
  applyLoading.value = true
  try {
    const data = await customerApplyPage({
      pageNo: applyPageNo.value,
      pageSize: applyPageSize,
      filters: applyFilters.value,
    })
    applyRows.value = data.records || []
    applyTotal.value = data.total || 0
  } catch (e) {
    show('加载拓店申请失败：' + (e.message || ''), 'error')
  } finally {
    applyLoading.value = false
  }
}
function onApplyQuery(filters) {
  applyFilters.value = { ...filters }
  applyPageNo.value = 1
  loadApply()
}
function onApplyReset() {
  applyFilters.value = {}
  applyPageNo.value = 1
  loadApply()
}
function applyPrevPage() {
  if (applyPageNo.value > 1) {
    applyPageNo.value -= 1
    loadApply()
  }
}
function applyNextPage() {
  if (applyPageNo.value * applyPageSize < applyTotal.value) {
    applyPageNo.value += 1
    loadApply()
  }
}

// ---- 拓店申请详情 ----
const applyDetailOpen = ref(false)
const applyDetailLoading = ref(false)
const applyDetail = ref(null)

async function openApplyDetail(row) {
  applyDetailOpen.value = true
  applyDetailLoading.value = true
  applyDetail.value = null
  try {
    applyDetail.value = await customerApplyDetail(row.applyId)
  } catch (e) {
    show('加载申请详情失败：' + (e.message || ''), 'error')
  } finally {
    applyDetailLoading.value = false
  }
}

// ---- 拓店审核通过 ----
const passOpen = ref(false)
const passSubmitting = ref(false)
const passApplyId = ref('')
const passCustomerName = ref('')
const passPriceGroupCode = ref('')
const passCreditLimit = ref('')
const passPriceGroups = ref([])
const passPriceGroupLoadFailed = ref(false)

async function loadPriceGroups() {
  passPriceGroupLoadFailed.value = false
  try {
    const rows = await get('/base/goods/price-groups')
    passPriceGroups.value = (rows || []).map(g => ({
      value: g.priceGroupCode,
      label: `${g.priceGroupName}（${g.priceGroupCode}）`,
    }))
  } catch (e) {
    // 价格组加载失败 → 降级为手工输入编码（后端仍可空）
    passPriceGroupLoadFailed.value = true
    passPriceGroups.value = []
  }
}

function openApplyPass(row) {
  passApplyId.value = row.applyId
  passCustomerName.value = row.customerName
  passPriceGroupCode.value = ''
  passCreditLimit.value = ''
  passOpen.value = true
}

async function submitApplyPass() {
  let creditLimit = passCreditLimit.value.trim()
  if (creditLimit !== '' && (isNaN(Number(creditLimit)) || Number(creditLimit) < 0)) {
    show('信用额度应为非负数字', 'warn')
    return
  }
  if (creditLimit === '') creditLimit = undefined
  passSubmitting.value = true
  try {
    const updated = await customerApplyAudit(passApplyId.value, {
      priceGroupCode: passPriceGroupCode.value || undefined,
      creditLimit,
    })
    passOpen.value = false
    if (updated.alreadyAudited) {
      show(`该申请已被其他审核员通过（客户编码 ${updated.createdCustomerCode || '-'}），以现有审核结果为准`, 'warn')
    } else {
      show(`审核通过，已生成客户档案 ${updated.createdCustomerCode || ''}`)
    }
    await refreshAfterApplyAction(passApplyId.value)
  } catch (e) {
    show('审核失败：' + (e.message || ''), 'error')
  } finally {
    passSubmitting.value = false
  }
}

// ---- 拓店驳回 ----
const rejectOpen = ref(false)
const rejectSubmitting = ref(false)
const rejectApplyId = ref('')
const rejectCustomerName = ref('')
const rejectReason = ref('')

function openApplyReject(row) {
  rejectApplyId.value = row.applyId
  rejectCustomerName.value = row.customerName
  rejectReason.value = ''
  rejectOpen.value = true
}

async function submitApplyReject() {
  if (!rejectReason.value.trim()) {
    show('请填写驳回原因', 'warn')
    return
  }
  rejectSubmitting.value = true
  try {
    await customerApplyReject(rejectApplyId.value, rejectReason.value.trim())
    rejectOpen.value = false
    show('已驳回，驳回原因将推送到业务员 APP')
    await refreshAfterApplyAction(rejectApplyId.value)
  } catch (e) {
    show('驳回失败：' + (e.message || ''), 'error')
  } finally {
    rejectSubmitting.value = false
  }
}

/** 审核/驳回成功后：刷新列表；详情抽屉开着则重载该申请详情（以后端为准）。 */
async function refreshAfterApplyAction(applyId) {
  await loadApply()
  if (applyDetailOpen.value && applyDetail.value?.applyId === applyId) {
    try {
      applyDetail.value = await customerApplyDetail(applyDetail.value.applyId)
    } catch (e) {
      show('刷新详情失败：' + (e.message || ''), 'error')
    }
  }
}

// ==================== 档案变更（change） ====================
const changeLoading = ref(false)
const changeRows = ref([])
const changeTotal = ref(0)
const changePageNo = ref(1)
const changePageSize = 20
const changeFilters = ref({})

const changeQueryFields = [
  {
    label: '状态',
    type: 'select',
    key: 'status',
    options: [
      { value: 'PENDING', label: '待审核' },
      { value: 'APPROVED', label: '已通过' },
      { value: 'REJECTED', label: '已驳回' },
      { value: 'CANCELLED', label: '已撤回' },
    ],
  },
  { label: '业务员编号', key: 'salesmanCode' },
]

async function loadChange() {
  changeLoading.value = true
  try {
    const data = await customerChangePage({
      pageNo: changePageNo.value,
      pageSize: changePageSize,
      filters: changeFilters.value,
    })
    changeRows.value = data.records || []
    changeTotal.value = data.total || 0
  } catch (e) {
    show('加载档案变更失败：' + (e.message || ''), 'error')
  } finally {
    changeLoading.value = false
  }
}
function onChangeQuery(filters) {
  changeFilters.value = { ...filters }
  changePageNo.value = 1
  loadChange()
}
function onChangeReset() {
  changeFilters.value = {}
  changePageNo.value = 1
  loadChange()
}
function changePrevPage() {
  if (changePageNo.value > 1) {
    changePageNo.value -= 1
    loadChange()
  }
}
function changeNextPage() {
  if (changePageNo.value * changePageSize < changeTotal.value) {
    changePageNo.value += 1
    loadChange()
  }
}

// ---- 档案变更详情 ----
const changeDetailOpen = ref(false)
const changeDetailLoading = ref(false)
const changeDetail = ref(null)

async function openChangeDetail(row) {
  changeDetailOpen.value = true
  changeDetailLoading.value = true
  changeDetail.value = null
  try {
    changeDetail.value = await customerChangeDetail(row.applyId)
  } catch (e) {
    show('加载变更详情失败：' + (e.message || ''), 'error')
  } finally {
    changeDetailLoading.value = false
  }
}

/** 白名单五类字段的中文标签（V143：多地址、联系人、电话、定位、门店照片）。 */
const FIELD_LABELS = {
  contactName: '联系人',
  mobile: '联系电话',
  storePhotoUrl: '门店照片',
  longitude: '定位（经度）',
  latitude: '定位（纬度）',
  addresses: '收货地址',
}

function parseJson(v) {
  if (!v) return {}
  try {
    return JSON.parse(String(v))
  } catch (e) {
    return null
  }
}

function rawOf(v) {
  if (v == null) return ''
  if (typeof v === 'object') return JSON.stringify(v)
  return String(v)
}

function addrText(a) {
  if (!a) return ''
  const region = [a.province, a.city, a.district].filter(Boolean).join('')
  return (region ? region + ' ' : '') + (a.detailAddress || '')
}

/** 快照是否含坐标定位（key 形态两种都可能：独立 longitude/latitude，或 location 对象）。 */
function locationOf(snap) {
  if (snap == null) return null
  if (typeof snap.location === 'object' && snap.location) {
    return { longitude: snap.location.longitude, latitude: snap.location.latitude }
  }
  if (snap.longitude != null || snap.latitude != null) {
    return { longitude: snap.longitude, latitude: snap.latitude }
  }
  return null
}

/**
 * before/after 快照按字段清晰对比。
 * 返回 { rows: [{key,label,before,after,changed}], unparseable }：
 *   - addresses 值原样保留（模板内结构化渲染多地址）；
 *   - longitude/latitude 合并成「定位」一行；
 *   - 快照无法解析时返回 unparseable=true，由模板展示原文兜底。
 */
function buildDiff(beforeJson, afterJson) {
  const before = parseJson(beforeJson)
  const after = parseJson(afterJson)
  if (before === null || after === null) return { rows: [], unparseable: true }

  const keys = [...new Set([...Object.keys(before), ...Object.keys(after)])].filter(k => k !== 'location')
  const rows = []
  for (const key of keys) {
    const b = before[key]
    const a = after[key]
    const changed = rawOf(b) !== rawOf(a)
    if (changed) {
      rows.push({ key, label: FIELD_LABELS[key] || key, before: b, after: a, changed: true })
    }
  }
  const beforeLoc = locationOf(before)
  const afterLoc = locationOf(after)
  const locChanged = rawOf(beforeLoc) !== rawOf(afterLoc)
  if (beforeLoc || afterLoc || locChanged) {
    rows.push({
      key: 'location',
      label: '定位（GPS）',
      before: beforeLoc,
      after: afterLoc,
      changed: locChanged,
    })
  }
  return { rows, unparseable: false }
}

/** 服务端 diff（SalesAppCustomerChangeService.diffOf 实施后返回）：形状未知，通用兜底渲染。 */
function backendDiffRows(diff) {
  if (!Array.isArray(diff)) return []
  return diff.map((d, i) => ({
    key: 'bdi-' + i,
    label: d.label || d.field || d.fieldName || d.fieldKey || `字段 ${i + 1}`,
    before: d.before ?? d.oldValue ?? d.old ?? '',
    after: d.after ?? d.newValue ?? d.new ?? '',
  }))
}

// ---- 档案变更审核动作 ----
const changeApproveOpen = ref(false)
const changeApproveSubmitting = ref(false)
const changeApproveId = ref('')
const changeApproveCustomer = ref('')

function openChangeApprove(row) {
  changeApproveId.value = row.applyId
  changeApproveCustomer.value = `${row.customerCode} ${row.customerName || ''}`
  changeApproveOpen.value = true
}

async function submitChangeApprove() {
  changeApproveSubmitting.value = true
  try {
    const updated = await customerChangeApprove(changeApproveId.value)
    changeApproveOpen.value = false
    if (updated.alreadyAudited) {
      show('该申请已被审核通过，以现有审核结果为准', 'warn')
    } else {
      show('已通过，变更已回写客户档案（客户仍可正常交易）')
    }
    await refreshAfterChangeAction()
  } catch (e) {
    show('审核失败：' + (e.message || ''), 'error')
  } finally {
    changeApproveSubmitting.value = false
  }
}

function openChangeReject(row) {
  changeApproveId.value = row.applyId
  changeApproveCustomer.value = `${row.customerCode} ${row.customerName || ''}`
  rejectCustomerName.value = `${row.customerCode} ${row.customerName || ''}`
  rejectReason.value = ''
  rejectOpen.value = true
}

async function submitChangeReject() {
  if (!rejectReason.value.trim()) {
    show('请填写驳回原因', 'warn')
    return
  }
  changeApproveSubmitting.value = true
  try {
    await customerChangeReject(changeApproveId.value, rejectReason.value.trim())
    rejectOpen.value = false
    show('已驳回，业务员 APP 将看到驳回原因')
    await refreshAfterChangeAction()
  } catch (e) {
    show('驳回失败：' + (e.message || ''), 'error')
  } finally {
    changeApproveSubmitting.value = false
  }
}

async function refreshAfterChangeAction() {
  loadChange()
  if (changeDetailOpen.value && changeDetail.value?.applyId === changeApproveId.value) {
    try {
      changeDetail.value = await customerChangeDetail(changeDetail.value.applyId)
    } catch (e) {
      show('刷新详情失败：' + (e.message || ''), 'error')
    }
  }
}

onMounted(() => {
  loadApply()
  loadChange()
  loadPriceGroups()
})
</script>

<template>
  <div class="module-body">
    <div class="page-ops">
      <b class="page-title">客户审核</b>
      <span class="muted">拓店申请与客户档案变更审核；通过后自动建档/回写并通知业务员</span>
      <span style="flex:1"></span>
      <button class="btn" @click="tab === 'apply' ? loadApply() : loadChange()">刷新</button>
    </div>

    <div class="tabs">
      <button v-for="t in tabs" :key="t.key" class="tab" :class="{ on: tab === t.key }" @click="switchTab(t.key)">
        {{ t.name }}
      </button>
    </div>

    <!-- ==================== 拓店申请页签 ==================== -->
    <template v-if="tab === 'apply'">
      <QueryBar :fields="applyQueryFields" @query="onApplyQuery" @reset="onApplyReset" />

      <div class="tablebox">
        <div class="toolbar"><b>拓店申请列表</b></div>
        <div class="scroll">
          <table>
            <thead>
              <tr>
                <th>申请单号</th>
                <th>门店名称</th>
                <th>联系人 / 电话</th>
                <th>经营地址</th>
                <th>渠道 / 等级</th>
                <th>业务员</th>
                <th>状态</th>
                <th>审核信息</th>
                <th>操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="applyLoading"><td colspan="9" class="empty">加载中…</td></tr>
              <tr v-else-if="!applyRows.length"><td colspan="9" class="empty">暂无数据</td></tr>
              <tr v-for="r in applyRows" :key="r.applyId">
                <td>{{ r.applyNo || r.applyId }}</td>
                <td class="detail-cell">{{ r.customerName }}</td>
                <td>{{ r.contactName }} · {{ r.mobile }}</td>
                <td class="detail-cell">{{ regionText(r) || '-' }}</td>
                <td>{{ [r.channelType, r.estimatedLevel].filter(Boolean).join(' / ') || '-' }}</td>
                <td>{{ r.applicantSalesmanName || r.applicantSalesmanCode || '-' }}</td>
                <td><span :class="['tag', APPLY_STATUS[r.status]?.cls || 'tag-gray']">{{ APPLY_STATUS[r.status]?.text || r.status }}</span></td>
                <td class="detail-cell">
                  <template v-if="r.status === 'APPROVED'">已建档 {{ r.createdCustomerCode || '-' }}</template>
                  <template v-else-if="r.status === 'REJECTED'">{{ r.rejectReason || '-' }}</template>
                  <template v-else>-</template>
                </td>
                <td>
                  <button class="lk" @click="openApplyDetail(r)">详情</button>
                  <template v-if="r.status === 'PENDING'">
                    <button class="lk danger" v-permission="PERM_REJECT" @click="openApplyReject(r)">驳回</button>
                    <button class="lk" v-permission="PERM_AUDIT" @click="openApplyPass(r)">通过</button>
                  </template>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <div class="pager">
          <span>共 {{ applyTotal }} 条</span>
          <button class="btn" :disabled="applyPageNo <= 1" @click="applyPrevPage">上一页</button>
          <span>第 {{ applyPageNo }} / {{ Math.max(1, Math.ceil(applyTotal / applyPageSize)) }} 页</span>
          <button class="btn" :disabled="applyPageNo * applyPageSize >= applyTotal" @click="applyNextPage">下一页</button>
        </div>
      </div>

      <!-- 拓店申请详情抽屉 -->
      <div v-if="applyDetailOpen" class="drawer-overlay drawer-lite" @click.self="applyDetailOpen = false">
        <div class="modal-lite-box">
          <div class="modal-lite-head">
            <b>拓店申请详情 · {{ applyDetail?.applyNo || '' }}</b>
            <button class="lk" @click="applyDetailOpen = false">关闭</button>
          </div>
          <div class="modal-lite-body">
            <div v-if="applyDetailLoading" class="tips-inline"><span>正在加载...</span></div>
            <template v-else-if="applyDetail">
              <div class="section-block" style="margin-top:0">
                <div class="grid4">
                  <div class="field"><label>门店名称</label><input :value="applyDetail.customerName || '-'" readonly /></div>
                  <div class="field"><label>联系人</label><input :value="applyDetail.contactName || '-'" readonly /></div>
                  <div class="field"><label>联系电话</label><input :value="applyDetail.mobile || '-'" readonly /></div>
                  <div class="field"><label>渠道 / 预估等级</label><input :value="[applyDetail.channelType, applyDetail.estimatedLevel].filter(Boolean).join(' / ') || '-'" readonly /></div>
                  <div class="field"><label>经营地址</label><input :value="regionText(applyDetail) || '-'" readonly /></div>
                  <div class="field"><label>GPS 定位</label><input :value="applyDetail.longitude != null && applyDetail.latitude != null ? `经度 ${applyDetail.longitude} · 纬度 ${applyDetail.latitude}` : '未定位'" readonly /></div>
                  <div class="field"><label>业务员</label><input :value="`${applyDetail.applicantSalesmanName || ''}（${applyDetail.applicantSalesmanCode || ''}）`" readonly /></div>
                  <div class="field"><label>提交时间</label><input :value="fmtTime(applyDetail.createdAt)" readonly /></div>
                  <div v-if="applyDetail.status !== 'PENDING'" class="field"><label>审核人 / 时间</label><input :value="`${applyDetail.auditedBy || '-'} / ${fmtTime(applyDetail.auditedAt)}`" readonly /></div>
                  <div v-if="applyDetail.auditPriceGroupCode" class="field"><label>审核价格组</label><input :value="applyDetail.auditPriceGroupCode" readonly /></div>
                  <div v-if="applyDetail.auditCreditLimit != null" class="field"><label>审核信用额度</label><input :value="String(applyDetail.auditCreditLimit)" readonly /></div>
                  <div v-if="applyDetail.createdCustomerCode" class="field"><label>生成客户编码</label><input :value="applyDetail.createdCustomerCode" readonly /></div>
                  <div v-if="applyDetail.rejectReason" class="field"><label>驳回原因</label><input :value="applyDetail.rejectReason" readonly /></div>
                </div>
              </div>

              <!-- 门店照片（真实 URL 预览） -->
              <div class="section-block">
                <div class="toolbar"><b>门店照片</b></div>
                <div v-if="safeAssetUrl(applyDetail.storePhotoUrl)" class="photo-grid">
                  <AuthenticatedAsset :src="applyDetail.storePhotoUrl" alt="门店照片" class="photo-item" />
                </div>
                <div v-else class="tips-inline"><span>未上传门店照片</span></div>
              </div>
            </template>
          </div>
          <div class="modal-lite-foot">
            <span class="muted" style="flex:1">
              <template v-if="applyDetail?.status === 'PENDING'">
                通过后立即生成客户档案并通知提交业务员；驳回需填写原因。
              </template>
              <template v-else>该申请已审核，不可重复操作（重复审核以后端为准）。</template>
            </span>
            <button class="btn" @click="applyDetailOpen = false">关闭</button>
            <button v-if="applyDetail?.status === 'PENDING'" class="btn danger" v-permission="PERM_REJECT"
                    @click="openApplyReject(applyDetail)">驳回</button>
            <button v-if="applyDetail?.status === 'PENDING'" class="btn primary" v-permission="PERM_AUDIT"
                    @click="openApplyPass(applyDetail)">审核通过</button>
          </div>
        </div>
      </div>
    </template>

    <!-- ==================== 档案变更页签 ==================== -->
    <template v-else>
      <QueryBar :fields="changeQueryFields" @query="onChangeQuery" @reset="onChangeReset" />

      <div class="tablebox">
        <div class="toolbar"><b>档案变更申请列表</b></div>
        <div class="scroll">
          <table>
            <thead>
              <tr>
                <th>申请单号</th>
                <th>客户</th>
                <th>变更摘要</th>
                <th>变更说明</th>
                <th>业务员</th>
                <th>状态</th>
                <th>审核信息</th>
                <th>操作</th>
              </tr>
            </thead>
            <tbody>
              <tr v-if="changeLoading"><td colspan="8" class="empty">加载中…</td></tr>
              <tr v-else-if="!changeRows.length"><td colspan="8" class="empty">暂无数据</td></tr>
              <tr v-for="r in changeRows" :key="r.applyId">
                <td>{{ r.applyId }}</td>
                <td class="detail-cell">{{ r.customerCode }} {{ r.customerName || '' }}</td>
                <td class="detail-cell">{{ r.summary || '档案变更' }}</td>
                <td class="detail-cell">{{ r.reason || '-' }}</td>
                <td>{{ r.applicantSalesmanName || r.applicantSalesmanCode || '-' }}</td>
                <td><span :class="['tag', CHANGE_STATUS[r.status]?.cls || 'tag-gray']">{{ CHANGE_STATUS[r.status]?.text || r.status }}</span></td>
                <td class="detail-cell">
                  <template v-if="r.status === 'APPROVED'">{{ r.auditedBy || '-' }} / {{ fmtTime(r.auditedAt) }}</template>
                  <template v-else-if="r.status === 'REJECTED'">{{ r.auditReason || '-' }}</template>
                  <template v-else>-</template>
                </td>
                <td>
                  <button class="lk" @click="openChangeDetail(r)">详情</button>
                  <template v-if="r.status === 'PENDING'">
                    <button class="lk danger" v-permission="PERM_REJECT" @click="openChangeReject(r)">驳回</button>
                    <button class="lk" v-permission="PERM_AUDIT" @click="openChangeApprove(r)">通过</button>
                  </template>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <div class="pager">
          <span>共 {{ changeTotal }} 条</span>
          <button class="btn" :disabled="changePageNo <= 1" @click="changePrevPage">上一页</button>
          <span>第 {{ changePageNo }} / {{ Math.max(1, Math.ceil(changeTotal / changePageSize)) }} 页</span>
          <button class="btn" :disabled="changePageNo * changePageSize >= changeTotal" @click="changeNextPage">下一页</button>
        </div>
      </div>

      <!-- 档案变更详情抽屉 -->
      <div v-if="changeDetailOpen" class="drawer-overlay drawer-lite" @click.self="changeDetailOpen = false">
        <div class="modal-lite-box">
          <div class="modal-lite-head">
            <b>档案变更详情 · {{ changeDetail?.applyId || '' }}</b>
            <button class="lk" @click="changeDetailOpen = false">关闭</button>
          </div>
          <div class="modal-lite-body">
            <div v-if="changeDetailLoading" class="tips-inline"><span>正在加载...</span></div>
            <template v-else-if="changeDetail">
              <div class="section-block" style="margin-top:0">
                <div class="grid4">
                  <div class="field"><label>客户编码</label><input :value="changeDetail.customerCode || '-'" readonly /></div>
                  <div class="field"><label>客户名称</label><input :value="changeDetail.customerName || '-'" readonly /></div>
                  <div class="field"><label>状态</label><input :value="CHANGE_STATUS[changeDetail.status]?.text || changeDetail.status" readonly /></div>
                  <div class="field"><label>业务员</label><input :value="`${changeDetail.applicantSalesmanName || ''}（${changeDetail.applicantSalesmanCode || ''}）`" readonly /></div>
                  <div class="field"><label>提交时间</label><input :value="fmtTime(changeDetail.createdAt)" readonly /></div>
                  <div class="field"><label>变更说明</label><input :value="changeDetail.reason || '-'" readonly /></div>
                  <div v-if="changeDetail.status === 'APPROVED'" class="field"><label>审核人 / 时间</label><input :value="`${changeDetail.auditedBy || '-'} / ${fmtTime(changeDetail.auditedAt)}`" readonly /></div>
                  <div v-if="changeDetail.status === 'REJECTED'" class="field"><label>驳回原因</label><input :value="changeDetail.auditReason || '-'" readonly /></div>
                  <div v-if="changeDetail.status === 'CANCELLED'" class="field"><label>撤回时间</label><input :value="fmtTime(changeDetail.cancelledAt)" readonly /></div>
                  <div v-if="changeDetail.baseHash" class="field"><label>快照版本</label><input :value="String(changeDetail.baseHash).slice(0, 16) + '…'" readonly /></div>
                </div>
              </div>

              <!-- before/after 按字段对比 -->
              <div class="section-block">
                <div class="toolbar">
                  <b>档案变更对比（变更前 → 变更后）</b>
                  <span class="muted" style="margin-left:10px;font-weight:400">审核期间客户仍可正常交易；通过后按变更后档案生效</span>
                </div>
                <template v-if="buildDiff(changeDetail.beforeJson, changeDetail.afterJson).unparseable">
                  <div class="tips-inline"><span>快照无法解析，以下为原文：</span></div>
                  <pre class="raw-json">{{ changeDetail.beforeJson }}<br/>==========<br/>{{ changeDetail.afterJson }}</pre>
                </template>
                <template v-else>
                  <table class="diff-table">
                    <thead>
                      <tr><th style="width:110px">字段</th><th>变更前</th><th>变更后</th><th style="width:80px">状态</th></tr>
                    </thead>
                    <tbody>
                      <tr v-for="row in buildDiff(changeDetail.beforeJson, changeDetail.afterJson).rows" :key="row.key"
                          :class="{ changed: row.changed }">
                        <td>{{ row.label }}</td>
                        <td>
                          <!-- 多地址结构化 -->
                          <template v-if="row.key === 'addresses'">
                            <div v-for="(a, i) in row.before || []" :key="i" class="addr-line">
                              <span>{{ addrText(a) || '（空地址）' }}</span>
                              <span v-if="a.isDefault" class="addr-default">默认</span>
                            </div>
                            <span v-if="!(row.before || []).length" class="muted">未填写</span>
                          </template>
                          <!-- 门店照片 -->
                          <template v-else-if="row.key === 'storePhotoUrl'">
                            <AuthenticatedAsset v-if="safeAssetUrl(row.before)" :src="row.before" alt="变更前照片" class="photo-item sm" />
                            <span v-else class="muted">未上传</span>
                          </template>
                          <!-- 定位 -->
                          <template v-else-if="row.key === 'location'">
                            <template v-if="row.before">
                              {{ `经度 ${row.before.longitude ?? '-'} · 纬度 ${row.before.latitude ?? '-'}` }}
                            </template>
                            <span v-else class="muted">未定位</span>
                          </template>
                          <!-- 普通文本 -->
                          <template v-else>{{ rawOf(row.before) || '—' }}</template>
                        </td>
                        <td>
                          <template v-if="row.key === 'addresses'">
                            <div v-for="(a, i) in row.after || []" :key="i" class="addr-line">
                              <span>{{ addrText(a) || '（空地址）' }}</span>
                              <span v-if="a.isDefault" class="addr-default">默认</span>
                            </div>
                            <span v-if="!(row.after || []).length" class="muted">未填写</span>
                          </template>
                          <template v-else-if="row.key === 'storePhotoUrl'">
                            <AuthenticatedAsset v-if="safeAssetUrl(row.after)" :src="row.after" alt="变更后照片" class="photo-item sm" />
                            <span v-else class="muted">未上传</span>
                          </template>
                          <template v-else-if="row.key === 'location'">
                            <template v-if="row.after">
                              {{ `经度 ${row.after.longitude ?? '-'} · 纬度 ${row.after.latitude ?? '-'}` }}
                            </template>
                            <span v-else class="muted">未定位</span>
                          </template>
                          <template v-else>{{ rawOf(row.after) || '—' }}</template>
                        </td>
                        <td>
                          <span v-if="row.changed" class="tag tag-red">已变更</span>
                          <span v-else class="tag tag-gray">未变</span>
                        </td>
                      </tr>
                      <tr v-if="!buildDiff(changeDetail.beforeJson, changeDetail.afterJson).rows.length">
                        <td colspan="4" class="empty">快照字段无差异</td>
                      </tr>
                    </tbody>
                  </table>
                </template>
              </div>

              <!-- 服务端 diff（diffOf 实施后返回；形状未知，通用兜底展示） -->
              <div v-if="backendDiffRows(changeDetail.diff).length" class="section-block">
                <div class="toolbar"><b>服务端差异明细</b></div>
                <table class="diff-table">
                  <thead><tr><th style="width:140px">字段</th><th>变更前</th><th>变更后</th></tr></thead>
                  <tbody>
                    <tr v-for="row in backendDiffRows(changeDetail.diff)" :key="row.key">
                      <td>{{ row.label }}</td><td>{{ rawOf(row.before) || '—' }}</td><td>{{ rawOf(row.after) || '—' }}</td>
                    </tr>
                  </tbody>
                </table>
              </div>
            </template>
          </div>
          <div class="modal-lite-foot">
            <span class="muted" style="flex:1">
              <template v-if="changeDetail?.status === 'PENDING'">
                通过后按提交快照回写五类字段（联系人/电话/地址/定位/门店照片），名称、价格组、信用、账期与归属不随变更。
              </template>
              <template v-else>该申请已审核/撤回，不可重复操作。</template>
            </span>
            <button class="btn" @click="changeDetailOpen = false">关闭</button>
            <button v-if="changeDetail?.status === 'PENDING'" class="btn danger" v-permission="PERM_REJECT"
                    @click="openChangeReject(changeDetail)">驳回</button>
            <button v-if="changeDetail?.status === 'PENDING'" class="btn primary" v-permission="PERM_AUDIT"
                    @click="openChangeApprove(changeDetail)">审核通过</button>
          </div>
        </div>
      </div>
    </template>

    <!-- ==================== 审核通过对话框（拓店） ==================== -->
    <div v-if="passOpen" class="modal-lite" @click.self="passOpen = false">
      <div class="modal-lite-box confirm-box">
        <div class="modal-lite-head"><b>审核通过</b><button class="lk" @click="passOpen = false">关闭</button></div>
        <div class="modal-lite-body">
          <p>「<b>{{ passCustomerName }}</b>」审核通过后立即生成客户档案，并通知提交业务员。客户编码由系统自动分配。</p>
          <div class="grid2">
            <div class="field">
              <label>默认价格组</label>
              <select v-if="!passPriceGroupLoadFailed" v-model="passPriceGroupCode" class="sel">
                <option value="">（不指定）</option>
                <option v-for="g in passPriceGroups" :key="g.value" :value="g.value">{{ g.label }}</option>
              </select>
              <input v-else v-model="passPriceGroupCode" class="inp" placeholder="价格组加载失败，请手工输入编码" />
            </div>
            <div class="field">
              <label>信用额度（可空）</label>
              <input v-model="passCreditLimit" class="inp" type="number" min="0" step="0.01" placeholder="如 10000" />
            </div>
          </div>
          <div class="note">建档后可随时在客户档案中调整价格组与信用额度。</div>
        </div>
        <div class="modal-lite-foot">
          <button class="btn" @click="passOpen = false">取消</button>
          <button class="btn primary" :disabled="passSubmitting" @click="submitApplyPass">
            {{ passSubmitting ? '建档中...' : '确认建档' }}
          </button>
        </div>
      </div>
    </div>

    <!-- ==================== 档案变更审核通过确认 ==================== -->
    <div v-if="changeApproveOpen" class="modal-lite" @click.self="changeApproveOpen = false">
      <div class="modal-lite-box confirm-box">
        <div class="modal-lite-head"><b>审核通过</b><button class="lk" @click="changeApproveOpen = false">关闭</button></div>
        <div class="modal-lite-body">
          <p>确认通过客户 <b>{{ changeApproveCustomer }}</b> 的档案变更申请？</p>
          <div class="warn-box">
            通过后将按提交快照回写<b>联系人 / 电话 / 地址 / 定位 / 门店照片</b>五类字段，
            并通知提交业务员。<b>若该客户档案已被其他渠道修改，后端会拒绝并提示刷新后重审。</b>
          </div>
        </div>
        <div class="modal-lite-foot">
          <button class="btn" @click="changeApproveOpen = false">取消</button>
          <button class="btn primary" :disabled="changeApproveSubmitting" @click="submitChangeApprove">
            {{ changeApproveSubmitting ? '通过中...' : '确认通过' }}
          </button>
        </div>
      </div>
    </div>

    <!-- ==================== 驳回对话框（拓店 / 档案变更共用） ==================== -->
    <div v-if="rejectOpen" class="modal-lite" @click.self="rejectOpen = false">
      <div class="modal-lite-box confirm-box">
        <div class="modal-lite-head"><b>驳回申请</b><button class="lk" @click="rejectOpen = false">关闭</button></div>
        <div class="modal-lite-body">
          <p>驳回「<b>{{ rejectCustomerName }}</b>」的申请？驳回原因将推送到业务员 APP 并持久可见。</p>
          <textarea v-model="rejectReason" class="textarea" rows="4" maxlength="500"
                    placeholder="请填写驳回原因（必填，≤500 字）"></textarea>
        </div>
        <div class="modal-lite-foot">
          <button class="btn" @click="rejectOpen = false">取消</button>
          <button class="btn danger" :disabled="rejectSubmitting || changeApproveSubmitting" @click="tab === 'apply' ? submitApplyReject() : submitChangeReject()">
            {{ rejectSubmitting || changeApproveSubmitting ? '驳回中...' : '确认驳回' }}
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
.tag { display: inline-block; padding: 1px 8px; border-radius: 10px; font-size: 12px; white-space: nowrap; }
.tag-green { background: #e8f8ee; color: #1a9e54; }
.tag-gray { background: #f0f0f0; color: #888; }
.tag-red { background: #fdeaea; color: #d33; }
.tag-orange { background: #fdf2e3; color: #d08010; }
.tablebox td.detail-cell { max-width: 220px; font-size: 12px; color: #555; white-space: normal; overflow-wrap: anywhere; }
.empty { text-align: center; color: #999; padding: 14px; }
.tips-inline { color: #909399; font-size: 12px; padding: 8px 0; }

/* 页签 */
.tabs { display: flex; gap: 4px; margin-bottom: 8px; }
.tab {
  height: 30px; padding: 0 16px; border: 1px solid var(--line, #e5eaf2); border-radius: 8px;
  background: #fff; color: #174b7d; cursor: pointer; font-size: 13px;
}
.tab.on { background: var(--primary, #1d6fd1); color: #fff; border-color: var(--primary, #1d6fd1); font-weight: 700; }

/* 表格 */
.scroll { overflow: auto; flex: 1; min-height: 0; }
.tablebox table { width: 100%; border-collapse: collapse; font-size: 13px; }
.tablebox th, .tablebox td { border-bottom: 1px solid var(--line-soft, #f2f4f8); padding: 8px 10px; text-align: left; white-space: nowrap; }
.tablebox th { background: #f7fbff; color: #303133; font-weight: 600; text-align: center; }
.tablebox tr:hover td { background: #f7fbff; }
.toolbar { display: flex; align-items: center; padding: 10px 12px; border-bottom: 1px solid var(--line-soft, #f2f4f8); font-size: 14px; }

/* 详情 */
.grid2 { display: grid; grid-template-columns: repeat(2, 1fr); gap: 10px 18px; }
.field label { font-weight: 700; }
.sel, .inp { width: 100%; box-sizing: border-box; }
.note { font-size: 12px; color: #888; margin-top: 10px; }

/* 照片 */
.photo-grid { display: flex; flex-wrap: wrap; gap: 8px; }
.photo-item { display: inline-block; }
.photo-item img { width: 220px; height: 140px; object-fit: cover; border-radius: 8px; border: 1px solid #d7e5f6; }
.photo-item.sm img { width: 96px; height: 64px; }

/* 对比表 */
.diff-table { width: 100%; border-collapse: collapse; font-size: 13px; margin-top: 8px; }
.diff-table th, .diff-table td { border: 1px solid #ebedf0; padding: 7px 10px; text-align: left; vertical-align: top; }
.diff-table th { background: #f5f7fa; color: #303133; font-weight: 600; }
.diff-table tr.changed td { background: #fef0f0; }
.diff-table tr.changed td:first-child { color: #d33; font-weight: 600; }
.addr-line { display: flex; align-items: center; gap: 6px; padding: 1px 0; }
.addr-default { background: #e8f1fd; color: #1d6fd1; font-size: 11px; border-radius: 4px; padding: 0 5px; flex: none; }
.raw-json { background: #f8fafc; border: 1px solid #ebedf0; border-radius: 8px; padding: 10px; font-size: 12px; overflow: auto; white-space: pre-wrap; }

/* 对话框 */
.confirm-box { width: min(520px, 92vw); }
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
