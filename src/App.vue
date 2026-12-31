<script setup>
import { computed, nextTick, onMounted, ref } from 'vue'
import { Activity, ArrowUp, BarChart3, BookOpen, BrainCircuit, Check, ChevronDown, CircleHelp, FileText, HeartPulse, Menu, MessageCircle, Plus, ShieldCheck, Sparkles, Upload, X } from 'lucide-vue-next'

const policy = ref(''), policyName = ref('Loading sample policy…'), provider = ref('checking'), question = ref(''), busy = ref(false), error = ref(''), messages = ref([]), fileInput = ref(null), chatEnd = ref(null), mobileMenu = ref(false), analysis = ref(null), analyzing = ref(false)
const suggested = ['What does this policy cover?', 'How do I make a claim?', 'Are there any waiting periods?']
const ready = computed(() => policy.value.length > 20)
async function loadSample() { const r = await fetch('/api/sample-policy'); if (!r.ok) throw new Error('API unavailable'); const d = await r.json(); policy.value = d.text; policyName.value = d.name }
onMounted(async () => { try { const [h] = await Promise.all([fetch('/api/health').then(r => r.json()), loadSample()]); provider.value = h.ai_provider } catch { provider.value = 'offline'; policyName.value = 'Sample policy unavailable' } })
function startFresh() { messages.value = []; question.value = ''; error.value = '' }
async function analyzePolicy() { if (!ready.value || analyzing.value) return; analyzing.value = true; error.value = ''; try { const res = await fetch('/api/analyze-policy', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ policy_text: policy.value }) }); const data = await res.json(); if (!res.ok) throw new Error(data.detail || 'Could not analyze this policy'); analysis.value = data } catch (e) { error.value = e.message } finally { analyzing.value = false } }
async function uploadFile(event) { const file = event.target.files?.[0]; if (!file) return; error.value = ''; analysis.value = null; try { const fd = new FormData(); fd.append('file', file); const res = await fetch('/api/extract', { method: 'POST', body: fd }); const data = await res.json(); if (!res.ok) throw new Error(data.detail || 'Could not read that file'); policy.value = data.text; policyName.value = data.name; messages.value = [] } catch (e) { error.value = e.message } finally { event.target.value = '' } }
async function ask(text = question.value) { const q = text.trim(); if (!q || busy.value || !ready.value) return; question.value = ''; error.value = ''; messages.value.push({ role: 'user', content: q }); busy.value = true; await nextTick(); chatEnd.value?.scrollIntoView({ behavior: 'smooth' }); try { const history = messages.value.slice(0, -1).slice(-6).map(({ role, content }) => ({ role, content })); const res = await fetch('/api/ask', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ question: q, policy_text: policy.value, history }) }); const data = await res.json(); if (!res.ok) throw new Error(data.detail || 'Could not get an answer'); provider.value = data.mode || provider.value; messages.value.push({ role: 'assistant', content: data.answer, sources: data.sources || [] }) } catch (e) { error.value = e.message; messages.value.pop(); question.value = q } finally { busy.value = false; await nextTick(); chatEnd.value?.scrollIntoView({ behavior: 'smooth' }) } }
function onKey(e) { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); ask() } }
</script>

<template>
  <div class="app-shell">
    <aside class="sidebar" :class="{ 'sidebar-open': mobileMenu }">
      <a class="brand" href="#" @click.prevent="startFresh"><span class="brand-mark"><HeartPulse :size="21" stroke-width="2.4" /></span><span>lifeshield<span class="brand-ai">AI</span></span></a>
      <div class="side-label">YOUR WORKSPACE</div>
      <button class="nav-item active"><MessageCircle :size="17" /> Policy assistant</button>
      <button class="nav-item" @click="fileInput?.click()"><FileText :size="17" /> My documents <Plus :size="15" class="nav-trail" /></button>
      <div class="side-label recent-label">QUICK START</div>
      <button v-for="item in suggested" :key="item" class="quick-link" @click="ask(item)"><span class="quick-dot"></span>{{ item }}</button>
      <div class="sidebar-bottom"><div class="trust-card"><span class="trust-icon"><ShieldCheck :size="18" /></span><div><b>Policy data handling</b><p>Processed in memory. Asking AI sends policy text to the configured provider.</p></div></div><div class="profile-row"><div class="avatar">AK</div><div class="profile-meta"><b>Demo workspace</b><small>Student project</small></div><ChevronDown :size="16" class="muted" /></div></div>
    </aside>

    <main class="main-area">
      <header class="topbar"><div class="top-left"><button class="icon-button mobile-toggle" aria-label="Open menu" @click="mobileMenu = !mobileMenu"><Menu :size="19" /></button><span class="crumb-muted">Your workspace</span><span class="crumb-divider">/</span><span class="crumb-current">Policy assistant</span></div><div class="top-right"><div class="mode-pill"><span class="status-dot" :class="{ offline: provider === 'offline' }"></span>{{ provider === 'demo' ? 'Demo mode' : provider === 'offline' ? 'API offline' : provider === 'checking' ? 'Connecting' : 'AI connected' }}</div><button class="icon-button help-button" title="About this demo"><CircleHelp :size="18" /></button></div></header>

      <section class="workspace">
        <div class="content-wrap">
          <div class="eyebrow"><span class="eyebrow-icon"><Sparkles :size="13" /></span> YOUR POLICY, IN PLAIN LANGUAGE</div>
          <h1>Good afternoon.<br/><span>Let's make sense of it.</span></h1>
          <p class="subheading">Ask a question about your life insurance policy. Get a clear answer, with the source to back it up.</p>

          <div class="document-card"><div class="doc-leading"><div class="doc-icon"><FileText :size="19" /></div><div class="doc-info"><div class="doc-title">{{ policyName }}</div><div class="doc-sub">{{ ready ? 'Ready to explore · Fictional example' : 'Preparing your sample…' }}</div></div></div><div class="doc-actions"><span class="loaded-badge"><Check :size="13" /> {{ ready ? 'Loaded' : 'Loading' }}</span><span class="doc-divider"></span><button class="upload-btn" :disabled="!ready || analyzing" @click="analyzePolicy"><BarChart3 :size="15" /> {{ analyzing ? 'Analyzing…' : 'Analyze clauses' }}</button><button class="upload-btn" @click="fileInput?.click()"><Upload :size="15" /> Upload your own</button><input ref="fileInput" type="file" accept=".txt,.pdf" hidden @change="uploadFile" /></div></div>

          <section v-if="analysis" class="analytics-panel" aria-live="polite">
            <div class="analytics-heading"><span class="analytics-icon"><BrainCircuit :size="18" /></span><div><h2>Policy clause analysis</h2><p>{{ analysis.total_clauses }} clauses reviewed · Naive Bayes trained on synthetic examples</p></div><button class="icon-button" aria-label="Close analysis" @click="analysis = null"><X :size="17" /></button></div>
            <div class="analytics-summary"><div v-for="(count, category) in analysis.category_counts" :key="category" class="analytics-row"><span>{{ analysis.clauses.find(c => c.category === category)?.label || category }}</span><div class="analytics-track"><span :style="{ width: `${analysis.category_shares_pct[category]}%` }"></span></div><b>{{ count }} <small>({{ analysis.category_shares_pct[category] }}%)</small></b></div></div>
            <p class="analytics-note">Prototype analysis only. The uploaded policy is not added to model training. Check every classification against the issued policy; this is not underwriting or financial advice.</p>
          </section>

          <div class="chat-panel" :class="{ 'has-messages': messages.length }">
            <div v-if="!messages.length" class="empty-state"><div class="sparkle-orb"><Sparkles :size="21" /></div><h2>What would you like to know?</h2><p>Try a question below, or type your own.</p><div class="suggestion-list"><button v-for="(item, i) in suggested" :key="item" class="suggestion" @click="ask(item)"><span class="suggestion-number">0{{ i + 1 }}</span><span>{{ item }}</span><span class="suggestion-arrow">↗</span></button></div></div>
            <div v-else class="message-list"><div v-for="(msg, i) in messages" :key="i" class="message" :class="msg.role"><div v-if="msg.role === 'assistant'" class="assistant-avatar"><Sparkles :size="15" /></div><div class="message-body"><div class="message-label">{{ msg.role === 'assistant' ? 'Lifeshield assistant' : 'You' }}</div><div class="message-text">{{ msg.content }}</div><div v-if="msg.sources?.length" class="source-list"><div class="source-heading"><BookOpen :size="13" /> GROUNDED IN YOUR POLICY</div><blockquote v-for="source in msg.sources" :key="source.quote">“{{ source.quote }}”</blockquote></div></div></div><div v-if="busy" class="message assistant"><div class="assistant-avatar"><Sparkles :size="15" /></div><div class="message-body"><div class="message-label">Lifeshield assistant</div><div class="typing"><i></i><i></i><i></i></div></div></div><div ref="chatEnd"></div></div>
          </div>
          <div v-if="error" class="error-banner">{{ error }}</div>
          <div class="composer"><textarea v-model="question" :disabled="!ready || busy" rows="1" placeholder="Ask anything about this policy…" @keydown="onKey"></textarea><div class="composer-bottom"><span class="composer-hint"><span class="keyboard-key">↵</span> to send <span class="hint-separator">·</span> Shift + ↵ for new line</span><button class="send-button" :disabled="!question.trim() || busy || !ready" aria-label="Send question" @click="ask()"><ArrowUp :size="18" /></button></div></div>
          <div class="disclaimer"><ShieldCheck :size="14" /><span>AI can make mistakes. Always verify important details with your insurer and issued policy.</span></div>
          <footer class="page-footer"><span>Built as a student PoC</span><span class="footer-dot">·</span><span>Vue.js <span class="footer-plus">+</span> Python <span class="footer-plus">+</span> {{ provider === 'azure' ? 'Azure OpenAI' : provider === 'openai' ? 'OpenAI' : 'Generative AI' }}</span><span class="footer-right"><Activity :size="13" /> All systems {{ provider === 'offline' ? 'disconnected' : 'operational' }}</span></footer>
        </div>
      </section>
    </main>
    <div v-if="mobileMenu" class="mobile-scrim" @click="mobileMenu = false"></div>
  </div>
</template>
