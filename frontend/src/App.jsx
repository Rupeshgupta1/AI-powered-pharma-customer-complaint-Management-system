import ComplaintForm from "./components/ComplaintForm";
import CopilotPanel from "./components/CopilotPanel";

export default function App() {
  return (
    <div className="app-shell">
      <header className="app-header">
        <div className="app-header__logo">AI</div>
        <div>
          <div className="app-header__title">AIVOA</div>
          <div className="app-header__subtitle">Customer Complaint Management System</div>
        </div>
      </header>
      <main className="app-main">
        <ComplaintForm />
        <CopilotPanel />
      </main>
    </div>
  );
}
