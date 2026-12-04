<script setup>
/**
 * 拜访计划管理（原型屏 35 admin-visit-plan）：按日期/业务员查看计划与执行结果、
 * 逾期未访标红、后台代建计划。
 *
 * 接口（见 api/sales-admin.js，后端 com.erp.sales.admin.SalesVisitPlanAdminController）：
 *   POST /sales/admin/visit-plan/page|detail|create|remind
 *
 * 权限：sales.visit_plan.view 查看；sales.visit_plan.edit 后台代建/催办。
 *
 * 规则：
 *   - 状态/逾期口径一律以后端返回为准（过去日期仍待拜访，或当天计划时刻已超 2 小时未签到）；
 *   - 一期只做计划/签到/离店/结果，无轨迹、无五档异常、无主管复核，前端不增加；
 *   - 催办：真实调用 remind 端点给计划归属业务员发 VISIT 站内消息，返回真实 messageId；
 *     校验失败（计划不存在/越权/业务员无档案）时如实展示后端错误，不伪成功；
 *   - 后台代建严格按后端接口：planDate + salesmanCode + items[{customerCode, plannedAt?, remark?}]，
 *     items 顺序即拜访顺序（seq），客户必须 NORMAL 且归属该业务员（后端校验）；
 *   - 分页上限 200（后端钳制），本页固定 20 条/页。
 */
import { ref, onMounted } from 'vue'
import QueryBar from '../../components/QueryBar.vue'
import {
  visitPlanPage,
  visitPlanDetail,
  visitPlanCreate,
  visitPlanRemind,
} from '../../api/sales-admin.js'

const PERM_CREATE = 'sales.visit_plan.edit'

const feedback = ref('')
function show(msg, level = 'ok') {
  feedback.value = { level, msg }
  setTimeout(() => (feedback.value = ''), 6000)
}
function fmtTime(v) {
  return v == null || v === '' ? '-' : String(v).slice(0, 19)
}

// ==================== 状态字典 ====================
const ITEM_STATUS = {
  PENDING: { text: '待拜访', cls: 'tag-blue' },
  VISITING: { text: '拜访中', cls: 'tag-orange' },
  COMPLETED: { text: '已完成', cls: 'tag-green' },
}
const RESULT_LABELS = {
  ORDER: '下单',
  RECEIPT: '收款',
  RETURN: '退货',
  COMMUNICATION: '沟通',
}
function resultsText(results) {
  if (!results) return '-'
  return String(results).split(',').map(s => RESULT_LABELS[s.trim()] || s.trim()).filter(Boolean).join('、')
}

// ==================== 列表 ====================
const loading = ref(false)
const rows = ref([])
const total = ref(0)
const pageNo = ref(1)
const pageSize = 20
const filters = ref({})

const queryFields = [
  { label: '计划日期', type: 'date', key: 'planDate' },
  { label: '业务员编号', key: 'salesmanCode' },
]

async function loadList() {
  loading.value = true
  try {
    const data = await visitPlanPage({
      pageNo: pageNo.value,
      pageSize,
      filters: filters.value,
    })
    rows.value = data.records || []
    total.value = data.total || 0
  } catch (e) {
    show('加载拜访计划失败：' + (e.message || ''), 'error')
  } finally {
    loading.value = false
  }
}
function onQuery(f) {
  filters.value = { ...f }
  pageNo.value = 1
  loadList()
}
function onReset() {
  filters.value = {}
  pageNo.value = 1
  loadList()
}
function prevPage() {
  if (pageNo.value > 1) {
    pageNo.value -= 1
    loadList()
  }
}
function nextPage() {
  if (pageNo.value * pageSize < total.value) {
    pageNo.value += 1
    loadList()
  }
}

// ==================== 详情 ====================
const detailOpen = ref(false)
const detailLoading = ref(false)
const detail = ref(null)

async function openDetail(row) {
  detailOpen.value = true
  detailLoading.value = true
  detail.value = null
  try {
    detail.value = await visitPlanDetail(row.planId)
  } catch (e) {
    show('加载计划详情失败：' + (e.message || ''), 'error')
  } finally {
    detailLoading.value = false
  }
}

// ==================== 催办 ====================
const reminding = ref(false)
async function remind() {
  if (!detail.value || !detail.value.planId || reminding.value) return
  reminding.value = true
  try {
    const result = await visitPlanRemind(detail.value.planId)
    show(`已催办 ${result.salesmanName || result.salesmanCode || ''}（${result.salesmanCode || ''}），`
      + `站内消息 ${result.messageId || ''}`)
  } catch (e) {
    show('催办失败：' + (e.message || ''), 'error')
  } finally {
    reminding.value = false
  }
}

// ==================== 后台代建 ====================
const createOpen = ref(false)
const createSubmitting = ref(false)
const createPlanDate = ref('')
const createSalesmanCode = ref('')
const createRemark = ref('')
const createItems = ref([{ customerCode: '', plannedAt: '', remark: '' }])

function dateWithOffset(offsetDays = 0) {
  const d = new Date()
  d.setDate(d.getDate() + offsetDays)
  const m = String(d.getMonth() + 1).padStart(2, '0')
  const day = String(d.getDate()).padStart(2, '0')
  return `${d.getFullYear()}-${m}-${day}`
}

function today() {
  return dateWithOffset()
}

function maxPlanDate() {
  return dateWithOffset(6)
}

function openCreate() {
  createPlanDate.value = today()
  createSalesmanCode.value = ''
  createRemark.value = ''
  createItems.value = [{ customerCode: '', plannedAt: '', remark: '' }]
  createOpen.value = true
}

function addItem() {
  createItems.value.push({ customerCode: '', plannedAt: '', remark: '' })
}
function removeItem(i) {
  if (createItems.value.length > 1) createItems.value.splice(i, 1)
}

async function submitCreate() {
  if (!createPlanDate.value) {
    show('请选择计划日期', 'warn')
    return
  }
  if (createPlanDate.value < today() || createPlanDate.value > maxPlanDate()) {
    show('只能代建今天起未来 7 天内的拜访计划', 'warn')
    return
  }
  if (!createSalesmanCode.value.trim()) {
    show('请填写业务员编号', 'warn')
    return
  }
  const items = createItems.value
    .filter(i => i.customerCode && i.customerCode.trim())
    .map(i => ({
      customerCode: i.customerCode.trim(),
      plannedAt: i.plannedAt || undefined,
      remark: i.remark && i.remark.trim() ? i.remark.trim() : undefined,
    }))
  if (!items.length) {
    show('请至少添加一个拜访客户', 'warn')
    return
  }
  createSubmitting.value = true
  try {
    const created = await visitPlanCreate({
      planDate: createPlanDate.value,
      salesmanCode: createSalesmanCode.value.trim(),
      remark: createRemark.value && createRemark.value.trim() ? createRemark.value.trim() : undefined,
      items,
    })
    createOpen.value = false
    show(`已代建拜访计划 ${created.planId}，共 ${created.itemCount || 0} 家门店`)
    pageNo.value = 1
    loadList()
  } catch (e) {
    show('代建失败：' + (e.message || ''), 'error')
  } finally {
    createSubmitting.value = false
  }
}

onMounted(loadList)
</script>

<template>
  <div class="module-body">
    <div class="page-ops">
      <b class="page-title">拜访计划管理</b>
      <span class="muted">按日期/业务员查看计划执行；过去日期仍待拜访，或当天计划时刻超 2 小时未签到即逾期</span>
      <span style="flex:1"></span>
      <button class="btn" @click="loadList">刷新</button>
      <button class="btn primary" v-permission="PERM_CREATE" @click="openCreate">＋ 代业务员创建计划</button>
    </div>

    <QueryBar :fields="queryFields" @query="onQuery" @reset="onReset" />

    <div class="tablebox">
      <div class="toolbar"><b>拜访计划列表</b></div>
      <div class="scroll">
        <table>
          <thead>
            <tr>
              <th>计划日期</th>
              <th>业务员</th>
              <th>来源</th>
              <th>门店数</th>
              <th>待拜访</th>
              <th>已完成</th>
              <th>备注</th>
              <th>创建信息</th>
              <th>操作</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="loading"><td colspan="9" class="empty">加载中…</td></tr>
            <tr v-else-if="!rows.length"><td colspan="9" class="empty">暂无数据</td></tr>
            <tr v-for="r in rows" :key="r.planId">
              <td>{{ r.planDate }}</td>
              <td>{{ r.salesmanName || '-' }}（{{ r.salesmanCode }}）</td>
              <td>
                <span v-if="r.source === 'ADMIN'" class="tag tag-blue">后台代建</span>
                <span v-else class="tag tag-gray">业务员自建</span>
              </td>
              <td class="num">{{ r.itemCount || 0 }}</td>
              <td class="num">{{ r.pendingCount || 0 }}</td>
              <td class="num">{{ r.completedCount || 0 }}</td>
              <td class="detail-cell">{{ r.remark || '-' }}</td>
              <td>{{ r.createdBy || '-' }} / {{ fmtTime(r.createdAt) }}</td>
              <td><button class="lk" @click="openDetail(r)">详情</button></td>
            </tr>
          </tbody>
        </table>
      </div>
      <div class="pager">
        <span>共 {{ total }} 条</span>
        <button class="btn" :disabled="pageNo <= 1" @click="prevPage">上一页</button>
        <span>第 {{ pageNo }} / {{ Math.max(1, Math.ceil(total / pageSize)) }} 页</span>
        <button class="btn" :disabled="pageNo * pageSize >= total" @click="nextPage">下一页</button>
      </div>
    </div>

    <!-- 详情抽屉 -->
    <div v-if="detailOpen" class="drawer-overlay drawer-lite" @click.self="detailOpen = false">
      <div class="modal-lite-box">
        <div class="modal-lite-head">
          <b>拜访计划详情 · {{ detail?.planId || '' }}</b>
          <button class="lk" @click="detailOpen = false">关闭</button>
        </div>
        <div class="modal-lite-body">
          <div v-if="detailLoading" class="tips-inline"><span>正在加载...</span></div>
          <template v-else-if="detail">
            <div class="section-block" style="margin-top:0">
              <div class="amount-cards">
                <div class="amount-card">
                  <span>计划门店</span>
                  <b>{{ detail.stats?.itemCount || 0 }}</b>
                  <small>本计划明细条数</small>
                </div>
                <div class="amount-card">
                  <span>已完成</span>
                  <b>{{ detail.stats?.completedCount || 0 }}</b>
                  <small>状态为已完成</small>
                </div>
                <div class="amount-card">
                  <span>有效拜访</span>
                  <b>{{ detail.stats?.validCount || 0 }}</b>
                  <small>签到+离店+结果齐全</small>
                </div>
                <div class="amount-card" :class="{ diff: (detail.stats?.overdueCount || 0) > 0 }">
                  <span>逾期未访</span>
                  <b>{{ detail.stats?.overdueCount || 0 }}</b>
                  <small>过去待拜访或当天超 2 小时未签到</small>
                </div>
              </div>
            </div>

            <div class="section-block">
              <div class="grid4">
                <div class="field"><label>计划日期</label><input :value="detail.planDate || '-'" readonly /></div>
                <div class="field"><label>业务员</label><input :value="`${detail.salesmanName || ''}（${detail.salesmanCode || ''}）`" readonly /></div>
                <div class="field"><label>来源</label><input :value="detail.source === 'ADMIN' ? '后台代建' : '业务员自建'" readonly /></div>
                <div class="field"><label>计划备注</label><input :value="detail.remark || '-'" readonly /></div>
              </div>
            </div>

            <div class="section-block">
              <div class="toolbar"><b>拜访明细（{{ detail.items?.length || 0 }} 条）</b></div>
              <div class="scroll">
                <table>
                  <thead>
                    <tr>
                      <th style="width:44px">顺序</th>
                      <th>客户</th>
                      <th>计划时刻</th>
                      <th>状态</th>
                      <th>执行信息</th>
                      <th>结果</th>
                      <th class="num">成单金额</th>
                    </tr>
                  </thead>
                  <tbody>
                    <tr v-for="it in detail.items || []" :key="it.itemId" :class="{ overdue: it.overdue }">
                      <td>{{ it.seq }}</td>
                      <td class="detail-cell">{{ it.customerCode }} {{ it.customerName || '' }}</td>
                      <td>
                        {{ it.plannedAt || '-' }}
                        <span v-if="it.overdue" class="tag tag-red">逾期未访</span>
                      </td>
                      <td><span :class="['tag', ITEM_STATUS[it.status]?.cls || 'tag-gray']">{{ ITEM_STATUS[it.status]?.text || it.status }}</span></td>
                      <td class="detail-cell">
                        <template v-if="it.visited">
                          {{ it.checkinTime ? '签到 ' + fmtTime(it.checkinTime) : '' }}
                          {{ it.leaveTime ? ' · 离店 ' + fmtTime(it.leaveTime) : '' }}
                        </template>
                        <template v-else>-</template>
                      </td>
                      <td>
                        {{ resultsText(it.results) }}
                        <span v-if="it.validVisit" class="tag tag-green">有效</span>
                        <span v-else-if="it.visited" class="tag tag-gray">无效</span>
                      </td>
                      <td class="num">{{ it.orderAmount != null ? '¥ ' + Number(it.orderAmount).toFixed(2) : '-' }}</td>
                    </tr>
                    <tr v-if="!(detail.items || []).length"><td colspan="7" class="empty">本计划无拜访明细</td></tr>
                  </tbody>
                </table>
              </div>
              <div v-if="(detail.stats?.overdueCount || 0) > 0" class="warn-line">
                存在逾期未访门店：过去日期仍待拜访，或当天计划时刻已超过当前时间 2 小时仍未签到。
              </div>
            </div>
          </template>
        </div>
        <div class="modal-lite-foot">
          <span class="muted" style="flex:1">计划执行统计口径与逾期标志均由后端计算。</span>
          <button class="btn" v-permission="PERM_CREATE" :disabled="reminding" @click="remind">
            {{ reminding ? '催办中...' : '催办业务员' }}
          </button>
          <button class="btn" @click="detailOpen = false">关闭</button>
        </div>
      </div>
    </div>

    <!-- 后台代建对话框 -->
    <div v-if="createOpen" class="modal-lite" @click.self="createOpen = false">
      <div class="modal-lite-box create-box">
        <div class="modal-lite-head"><b>代业务员创建拜访计划</b><button class="lk" @click="createOpen = false">关闭</button></div>
        <div class="modal-lite-body">
          <div class="grid4">
            <div class="field">
              <label>计划日期</label>
              <input v-model="createPlanDate" type="date" :min="today()" :max="maxPlanDate()" />
            </div>
            <div class="field">
              <label>业务员编号</label>
              <input v-model="createSalesmanCode" class="inp" placeholder="人员编号（如 S001）" />
            </div>
            <div class="field" style="grid-column: span 2">
              <label>计划备注（可空）</label>
              <input v-model="createRemark" class="inp" placeholder="如：侧重新品铺市" />
            </div>
          </div>

          <div class="toolbar" style="margin-top:12px">
            <b>拜访门店（{{ createItems.length }} 家）</b>
            <span class="muted" style="margin-left:10px;font-weight:400">门店按添加顺序安排拜访（后端按 items 顺序生成序号）；客户须 NORMAL 且归属该业务员</span>
          </div>
          <table class="create-table">
            <thead>
              <tr>
                <th style="width:170px">客户编码</th>
                <th style="width:110px">计划时刻</th>
                <th>明细备注（可空）</th>
                <th style="width:60px"></th>
              </tr>
            </thead>
            <tbody>
              <tr v-for="(it, i) in createItems" :key="i">
                <td><input v-model="it.customerCode" class="inp" placeholder="客户编码（如 C00128）" /></td>
                <td><input v-model="it.plannedAt" type="time" class="inp" /></td>
                <td><input v-model="it.remark" class="inp" placeholder="如：侧重新品铺市" /></td>
                <td><button class="lk danger" :disabled="createItems.length <= 1" @click="removeItem(i)">删除</button></td>
              </tr>
            </tbody>
          </table>
          <button class="btn" style="margin-top:8px" @click="addItem">＋ 添加门店</button>
        </div>
        <div class="modal-lite-foot">
          <span class="muted" style="flex:1">同一业务员同一天只能存在一个计划（后端唯一约束）。</span>
          <button class="btn" @click="createOpen = false">取消</button>
          <button class="btn primary" :disabled="createSubmitting" @click="submitCreate">
            {{ createSubmitting ? '创建中...' : '保存拜访计划' }}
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
.tag-blue { background: #e8f1fd; color: #1d6fd1; }
.num { text-align: right; font-variant-numeric: tabular-nums; }
.detail-cell { max-width: 220px; font-size: 12px; color: #555; }
.empty { text-align: center; color: #999; padding: 14px; }
.tips-inline { color: #909399; font-size: 12px; padding: 8px 0; }

.scroll { overflow: auto; flex: 1; min-height: 0; }
.tablebox table { width: 100%; border-collapse: collapse; font-size: 13px; }
.tablebox th, .tablebox td { border-bottom: 1px solid var(--line-soft, #f2f4f8); padding: 8px 10px; text-align: left; white-space: nowrap; }
.tablebox th { background: #f7fbff; color: #303133; font-weight: 600; text-align: center; }
.tablebox tr:hover td { background: #f7fbff; }
.toolbar { display: flex; align-items: center; padding: 10px 12px; border-bottom: 1px solid var(--line-soft, #f2f4f8); font-size: 14px; }

/* 详情统计卡 */
.amount-cards { display: grid; grid-template-columns: repeat(4, 1fr); gap: 10px; }
.amount-card {
  background: #fafbfc; border: 1px solid var(--line, #e5eaf2); border-radius: 10px;
  padding: 12px 14px; text-align: center;
}
.amount-card span { display: block; color: #888; font-size: 12px; margin-bottom: 6px; }
.amount-card b { font-size: 18px; color: #174b7d; }
.amount-card small { display: block; color: #98a2b3; font-size: 11px; margin-top: 6px; }
.amount-card.diff { border-color: #f3c67c; background: #fdf6ea; }
.amount-card.diff b { color: #d08010; }

/* 逾期行 */
tr.overdue td { background: #fdf2f2; }
tr.overdue td:first-child { box-shadow: inset 3px 0 0 #d33; }

.warn-line {
  margin-top: 8px; padding: 8px 12px; font-size: 12px; color: #b07010;
  background: #fdf6ea; border: 1px solid #f3d9a8; border-radius: 6px;
}

/* 代建表单 */
.create-box { width: min(760px, 94vw); }
.inp { width: 100%; box-sizing: border-box; }
.create-table { width: 100%; border-collapse: collapse; font-size: 13px; margin-top: 6px; }
.create-table th, .create-table td { border-bottom: 1px solid var(--line-soft, #f2f4f8); padding: 6px 6px 6px 0; text-align: left; }
.create-table th { color: #909399; font-weight: 600; font-size: 12px; }
.create-table .inp { min-width: 0; }
</style>
