<template>
  <div class="admin-card">
    <div class="admin-card-title">历史业务员归属异常核对</div>
    <p class="admin-desc">
      V135 只对全量员工档案中唯一同名记录自动补码。重名和缺档记录必须在此人工确认；历史单据仅补人员编号并保留原姓名快照，
      客户当前负责人同步姓名与编号。已有编号不会在此被覆盖。
    </p>
    <div class="owner-filters">
      <select v-model="filters.status" @change="reload">
        <option value="OPEN">待核对</option>
        <option value="RESOLVED">已核对</option>
        <option value="">全部状态</option>
      </select>
      <select v-model="filters.tableName" @change="reload">
        <option value="">全部数据表</option>
        <option value="base_customer">客户档案</option>
        <option value="sales_order">销售订单</option>
        <option value="sales_outbound">销售出库</option>
        <option value="fin_ar">应收单</option>
      </select>
      <input v-model.trim="filters.keyword" placeholder="单号 / 历史姓名 / 记录键" @keyup.enter="reload">
      <button class="btn-primary" :disabled="loading" @click="reload">查询</button>
    </div>

    <div class="owner-table-wrap">
      <table class="owner-table">
        <thead><tr>
          <th>单据 / 记录</th><th>数据表</th><th>历史姓名</th><th>异常原因</th>
          <th>状态</th><th>核对信息</th><th>操作</th>
        </tr></thead>
        <tbody>
          <tr v-for="row in records" :key="row.exceptionId">
            <td><b>{{ row.recordNo || row.recordKey }}</b><small>{{ row.recordKey }}</small></td>
            <td>{{ tableLabel(row.tableName) }}</td>
            <td>{{ row.salesmanName }}</td>
            <td>{{ row.reason === 'AMBIGUOUS_NAME' ? '同名多人' : '无匹配档案' }}</td>
            <td><span :class="row.status === 'OPEN' ? 'owner-open' : 'owner-closed'">{{ row.status === 'OPEN' ? '待核对' : '已核对' }}</span></td>
            <td><template v-if="row.status === 'RESOLVED'">{{ row.resolvedBy }} · {{ fmtTime(row.resolvedAt) }}<small>{{ row.remark }}</small></template><span v-else>—</span></td>
            <td><button v-if="row.status === 'OPEN'" class="owner-link" @click="openReview(row)">选择人员并核对</button><span v-else>—</span></td>
          </tr>
          <tr v-if="!loading && !records.length"><td colspan="7" class="owner-empty">当前条件下没有归属异常</td></tr>
          <tr v-if="loading"><td colspan="7" class="owner-empty">正在读取…</td></tr>
        </tbody>
      </table>
    </div>
    <div class="owner-pager">
      <span>共 {{ total }} 条</span>
      <button :disabled="pageNo <= 1 || loading" @click="turnPage(-1)">上一页</button>
      <span>第 {{ pageNo }} 页</span>
      <button :disabled="pageNo * pageSize >= total || loading" @click="turnPage(1)">下一页</button>
    </div>

    <div v-if="active" class="owner-mask" @click.self="closeReview">
      <div class="owner-dialog">
        <div class="owner-dialog-title">确认历史归属</div>
        <p class="owner-dialog-record">{{ tableLabel(active.tableName) }}：{{ active.recordNo || active.recordKey }}<br>历史姓名：{{ active.salesmanName }}</p>
        <label>搜索员工（含离职档案）</label>
        <div class="owner-employee-search">
          <input v-model.trim="employeeKeyword" placeholder="姓名 / 编号 / 部门" @keyup.enter="loadEmployees">
          <button :disabled="employeeLoading" @click="loadEmployees">搜索</button>
        </div>
        <select v-model="selectedCode" class="owner-employee-select">
          <option value="">请选择确认后的业务员</option>
          <option v-for="employee in employees" :key="employee.employeeCode" :value="employee.employeeCode">
            {{ employee.employeeName }}（{{ employee.employeeCode }}）{{ employee.department || '无部门' }} · {{ employee.status === 'NORMAL' ? '在职' : '停用/离职' }}
          </option>
        </select>
        <label>核对依据</label>
        <textarea v-model.trim="remark" maxlength="500" placeholder="必填，例如：纸质单据、客户确认或主管核对结果"></textarea>
        <div class="owner-dialog-actions">
          <button :disabled="resolving" @click="closeReview">取消</button>
          <button class="btn-primary" :disabled="resolving || !selectedCode || !remark" @click="confirmReview">{{ resolving ? '提交中…' : '确认并修正' }}</button>
        </div>
      </div>
    </div>
  </div>
</template>

<script setup>
import { onMounted, reactive, ref } from 'vue'
import { ownershipEmployeeCandidates, ownershipExceptionPage, resolveOwnershipException } from '@/api/report-center.js'

const filters = reactive({ status: 'OPEN', tableName: '', keyword: '' })
const records = ref([])
const total = ref(0)
const pageNo = ref(1)
const pageSize = 20
const loading = ref(false)
const active = ref(null)
const employeeKeyword = ref('')
const employees = ref([])
const selectedCode = ref('')
const remark = ref('')
const employeeLoading = ref(false)
const resolving = ref(false)

function tableLabel(value) {
  return ({ base_customer: '客户档案', sales_order: '销售订单', sales_outbound: '销售出库', fin_ar: '应收单' })[value] || value
}
function fmtTime(value) { return value ? String(value).replace('T', ' ').slice(0, 19) : '—' }
async function load() {
  loading.value = true
  try {
    const result = await ownershipExceptionPage({ ...filters, pageNo: pageNo.value, pageSize })
    records.value = result.records || []
    total.value = Number(result.total) || 0
  } catch (e) {
    alert('读取归属异常失败：' + (e.message || '未知错误'))
  } finally { loading.value = false }
}
function reload() { pageNo.value = 1; load() }
function turnPage(step) { pageNo.value += step; load() }
async function openReview(row) {
  active.value = row
  employeeKeyword.value = row.salesmanName || ''
  employees.value = []
  selectedCode.value = ''
  remark.value = ''
  await loadEmployees()
}
function closeReview() { if (!resolving.value) active.value = null }
async function loadEmployees() {
  employeeLoading.value = true
  try { employees.value = await ownershipEmployeeCandidates({ keyword: employeeKeyword.value }) || [] }
  catch (e) { alert('读取员工失败：' + (e.message || '未知错误')) }
  finally { employeeLoading.value = false }
}
async function confirmReview() {
  if (!selectedCode.value || !remark.value) return
  resolving.value = true
  try {
    await resolveOwnershipException({ exceptionId: active.value.exceptionId, employeeCode: selectedCode.value, remark: remark.value })
    active.value = null
    await load()
  } catch (e) { alert('核对失败：' + (e.message || '未知错误')) }
  finally { resolving.value = false }
}
onMounted(load)
</script>

<style scoped>
.owner-filters { display: flex; gap: 8px; flex-wrap: wrap; margin-bottom: 12px; }
.owner-filters input, .owner-filters select, .owner-dialog input, .owner-dialog select, .owner-dialog textarea {
  border: 1px solid #dcdfe6; border-radius: 4px; padding: 7px 9px; font-size: 13px; background: #fff;
}
.owner-filters input { width: 240px; }
.owner-table-wrap { overflow-x: auto; border: 1px solid #ebeef5; border-radius: 4px; }
.owner-table { border-collapse: collapse; width: 100%; min-width: 900px; font-size: 12.5px; }
.owner-table th, .owner-table td { text-align: left; padding: 9px 10px; border-bottom: 1px solid #ebeef5; vertical-align: top; }
.owner-table th { background: #f5f7fa; color: #606266; white-space: nowrap; }
.owner-table td small { display: block; color: #909399; margin-top: 3px; max-width: 260px; }
.owner-empty { text-align: center !important; color: #909399; padding: 24px !important; }
.owner-open { color: #e6a23c; }.owner-closed { color: #67c23a; }
.owner-link { border: 0; background: none; color: #1667e8; cursor: pointer; padding: 0; white-space: nowrap; }
.owner-pager { display: flex; justify-content: flex-end; align-items: center; gap: 10px; margin-top: 10px; font-size: 12px; color: #606266; }
.owner-pager button, .owner-dialog-actions button, .owner-employee-search button { padding: 5px 10px; }
.owner-mask { position: fixed; inset: 0; z-index: 1000; background: rgba(0,0,0,.35); display: flex; align-items: center; justify-content: center; }
.owner-dialog { width: min(520px, calc(100vw - 32px)); background: #fff; border-radius: 8px; padding: 20px; box-shadow: 0 8px 32px rgba(0,0,0,.2); }
.owner-dialog-title { font-size: 17px; font-weight: 700; }.owner-dialog-record { color: #606266; line-height: 1.8; }
.owner-dialog label { display: block; font-size: 13px; margin: 12px 0 6px; }
.owner-employee-search { display: flex; gap: 8px; }.owner-employee-search input { flex: 1; }
.owner-employee-select, .owner-dialog textarea { width: 100%; margin-top: 8px; box-sizing: border-box; }
.owner-dialog textarea { min-height: 80px; resize: vertical; margin-top: 0; }
.owner-dialog-actions { display: flex; justify-content: flex-end; gap: 10px; margin-top: 16px; }
button:disabled { opacity: .55; cursor: not-allowed; }
</style>
