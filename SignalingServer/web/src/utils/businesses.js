// The businesses list, for pages that show or pick the business of a row.

import { ref, onMounted } from 'vue'
import { ElMessage } from 'element-plus'
import { getBusinesses } from '../api/businesses.js'

export function useBusinesses() {
  const businesses = ref([])
  const businessName = (id) => businesses.value.find((b) => b.id === id)?.name || '-'
  onMounted(async () => {
    try {
      businesses.value = (await getBusinesses()).items || []
    } catch (e) {
      ElMessage.error(e.message)
    }
  })
  return { businesses, businessName }
}
