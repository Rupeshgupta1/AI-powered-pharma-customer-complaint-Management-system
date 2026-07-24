import { useDispatch, useSelector } from "react-redux";
import { useEffect, useState } from "react";
import { ShieldCheck, RotateCcw, CheckCircle2, AlertTriangle, Copy } from "lucide-react";
import { manualFieldEdit, resetForm } from "../store/complaintSlice";
import { commitComplaint } from "../api/client";

const STATUS_CLASS = {
  "Pending Triage": "status-badge--pending",
  "Ready to Commit": "status-badge--ready",
  Committed: "status-badge--committed",
};

function Field({ id, label, complaint, recentlyUpdated, onChange, placeholder, textarea, full }) {
  const value = complaint[id] || "";
  const flashed = recentlyUpdated.includes(id);
  const Tag = textarea ? "textarea" : "input";

  return (
    <div className={`form-field ${full ? "form-field--full" : ""}`}>
      <label htmlFor={id}>{label}</label>
      <Tag
        id={id}
        key={flashed ? `${id}-flash` : id}
        className={flashed ? "field-flash" : ""}
        value={value}
        placeholder={placeholder || "Awaiting AI extraction..."}
        onChange={(e) => onChange(id, e.target.value)}
      />
    </div>
  );
}

export default function ComplaintForm() {
  const dispatch = useDispatch();
  const { complaint, recentlyUpdatedFields, missingFields, duplicateMatches } = useSelector(
    (s) => s.complaint
  );
  const [committing, setCommitting] = useState(false);

  const handleChange = (field, value) => {
    dispatch(manualFieldEdit({ field, value }));
  };

  const handleReset = () => {
    if (window.confirm("Reset the form? This will clear the current complaint draft.")) {
      dispatch(resetForm());
    }
  };

  const handleCommit = async () => {
    if (!complaint.id) return;
    setCommitting(true);
    try {
      await commitComplaint(complaint.id);
      dispatch(manualFieldEdit({ field: "status", value: "Committed" }));
    } catch (e) {
      alert("Failed to commit complaint. Is the backend running?");
    } finally {
      setCommitting(false);
    }
  };

  const canCommit =
    complaint.status === "Ready to Commit" && !committing && complaint.id;

  return (
    <section className="panel">
      <div className="form-panel__header">
        <div>
          <h1 className="form-panel__title">Log Customer Complaint</h1>
          <p className="form-panel__subtitle">API &amp; FDF Quality Assurance Module</p>
        </div>
        <span className={`status-badge ${STATUS_CLASS[complaint.status] || "status-badge--pending"}`}>
          {complaint.status}
        </span>
      </div>

      <div className="form-panel__body">
        {duplicateMatches.length > 0 && (
          <div className="alert-banner alert-banner--danger">
            <Copy size={15} />
            <div>
              <strong>Possible duplicate complaint{duplicateMatches.length > 1 ? "s" : ""} detected.</strong>{" "}
              {duplicateMatches.map((d, i) => (
                <span key={d.id}>
                  {i > 0 && ", "}
                  #{d.id} ({d.match_reason})
                </span>
              ))}
              . Please verify before committing.
            </div>
          </div>
        )}

        {missingFields.length > 0 && complaint.product_name && (
          <div className="alert-banner alert-banner--warning">
            <AlertTriangle size={15} />
            <div>
              <strong>Completeness check:</strong> missing {missingFields.join(", ")}.
            </div>
          </div>
        )}

        <div className="form-section">
          <div className="form-section__label">1. Origin &amp; Customer Details</div>
          <div className="form-grid">
            <Field id="complaint_source" label="Complaint Source" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="customer_name" label="Customer Name" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
          </div>
        </div>

        <div className="form-section">
          <div className="form-section__label">2. Product &amp; Batch Identification</div>
          <div className="form-grid">
            <Field id="product_name" label="Product Name (API/FDF)" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="product_strength" label="Product Strength / Grade" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="batch_lot_number" label="Batch / Lot Number" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="affected_quantity" label="Affected Quantity" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="manufacturing_date" label="Manufacturing Date" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            <Field id="expiry_date" label="Expiry Date" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
          </div>
        </div>

        <div className="form-section">
          <div className="form-section__label">3. Facility &amp; Material Impact</div>
          <div className="form-grid">
            <Field id="originating_site_block" label="Originating Site / Block" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} placeholder="Awaiting AI classification..." />
            <Field id="impacted_npm" label="Impacted Non-Product Materials (NPM)" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} placeholder="e.g., Primary packaging..." />
          </div>
        </div>

        <div className="form-section">
          <div className="form-section__label">4. Defect Analysis</div>
          <div className="form-grid" style={{ marginBottom: 14 }}>
            <Field id="complaint_category" label="Complaint Category" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} full />
          </div>
          <div className="form-grid">
            <Field
              id="structured_defect_summary"
              label="Structured Defect Summary"
              complaint={complaint}
              recentlyUpdated={recentlyUpdatedFields}
              onChange={handleChange}
              placeholder="AI will synthesize the complaint into a formal QMS description..."
              textarea
              full
            />
          </div>

          <div className="risk-box" style={{ marginTop: 18 }}>
            <div className="risk-box__heading">
              <ShieldCheck size={15} /> AI Copilot Risk Assessment
            </div>
            <div className="form-grid">
              <Field id="severity_suggested" label="Severity (Suggested)" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
              <Field id="suggested_next_action" label="Suggested Next Action" complaint={complaint} recentlyUpdated={recentlyUpdatedFields} onChange={handleChange} />
            </div>
            <div className="form-grid">
              <Field
                id="initial_risk_assessment"
                label="Initial Risk Assessment"
                complaint={complaint}
                recentlyUpdated={recentlyUpdatedFields}
                onChange={handleChange}
                textarea
                full
              />
            </div>
            <div className="form-grid">
              <Field
                id="capa_recommendation"
                label="CAPA Recommendation"
                complaint={complaint}
                recentlyUpdated={recentlyUpdatedFields}
                onChange={handleChange}
                placeholder="Awaiting AI extraction..."
                textarea
                full
              />
            </div>
          </div>
        </div>
      </div>

      <div className="form-panel__footer">
        <button className="btn btn--ghost" onClick={handleReset}>
          <RotateCcw size={14} /> Reset Form
        </button>
        <button className="btn btn--primary" onClick={handleCommit} disabled={!canCommit}>
          <CheckCircle2 size={14} />
          {complaint.status === "Committed" ? "Committed" : committing ? "Committing..." : "Commit to QMS Ledger"}
        </button>
      </div>
    </section>
  );
}
