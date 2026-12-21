import { reactive } from 'vue'
import { userApi } from '../../js/api/user-api.js'

// Simple reactive auth state shared across components
export const authState = reactive({
  isLoggedIn: userApi.isLoggedIn(),
  userInfo: userApi.getUserInfo(),
})

export function updateAuthState() {
  authState.isLoggedIn = userApi.isLoggedIn()
  authState.userInfo = userApi.getUserInfo()
}
