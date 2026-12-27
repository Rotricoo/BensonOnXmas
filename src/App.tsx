import { lazy, Suspense } from 'react'
import { Navigate, Route, Routes } from 'react-router-dom'

const HostPage = lazy(() => import('./pages/HostPage').then((module) => ({ default: module.HostPage })))
const RoomHostPage = lazy(() => import('./pages/RoomHostPage').then((module) => ({ default: module.RoomHostPage })))
const ShowPage = lazy(() => import('./pages/ShowPage').then((module) => ({ default: module.ShowPage })))
const RecoverPage = lazy(() => import('./pages/RecoverPage').then((module) => ({ default: module.RecoverPage })))
const JoinPage = lazy(() => import('./pages/JoinPage').then((module) => ({ default: module.JoinPage })))

export default function App() {
  return (
    <Suspense fallback={<main className="panel">Carregando o Natal…</main>}>
      <Routes>
        <Route path="/" element={<Navigate to="/host" replace />} />
        <Route path="/host" element={<HostPage />} />
        <Route path="/host/:code" element={<RoomHostPage />} />
        <Route path="/room/:code" element={<ShowPage />} />
        <Route path="/recover/:code/:token" element={<RecoverPage />} />
        <Route path="/join/:code" element={<JoinPage />} />
        <Route path="*" element={<Navigate to="/host" replace />} />
      </Routes>
    </Suspense>
  )
}
