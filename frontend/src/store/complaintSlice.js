import { createSlice } from "@reduxjs/toolkit";

export const emptyComplaint = {
  id: null,
  complaint_source: "",
  customer_name: "",
  product_name: "",
  product_strength: "",
  batch_lot_number: "",
  manufacturing_date: "",
  expiry_date: "",
  affected_quantity: "",
  originating_site_block: "",
  impacted_npm: "",
  complaint_category: "",
  structured_defect_summary: "",
  severity_suggested: "",
  suggested_next_action: "",
  initial_risk_assessment: "",
  capa_recommendation: "",
  status: "Pending Triage",
};

const initialState = {
  complaint: { ...emptyComplaint },
  messages: [
    {
      role: "assistant",
      content:
        "Ready to process new complaints. You can paste the raw email from the customer, or upload a PDF of the complaint report. I will extract the data and run the initial risk assessment.",
    },
  ],
  recentlyUpdatedFields: [],
  isProcessing: false,
  extractionProgress: 0,
  missingFields: [],
  duplicateMatches: [],
};

const complaintSlice = createSlice({
  name: "complaint",
  initialState,
  reducers: {
    setProcessing(state, action) {
      state.isProcessing = action.payload;
    },
    setExtractionProgress(state, action) {
      state.extractionProgress = action.payload;
    },
    addUserMessage(state, action) {
      state.messages.push({ role: "user", content: action.payload });
    },
    applyAgentResult(state, action) {
      const { complaint, reply, updated_fields, missing_fields, duplicate_matches } =
        action.payload;
      state.complaint = { ...state.complaint, ...complaint };
      state.messages.push({ role: "assistant", content: reply });
      state.recentlyUpdatedFields = updated_fields || [];
      state.missingFields = missing_fields || [];
      state.duplicateMatches = duplicate_matches || [];
      state.isProcessing = false;
      state.extractionProgress = 0;
    },
    addErrorMessage(state, action) {
      state.messages.push({
        role: "assistant",
        content: action.payload || "Something went wrong. Please try again.",
        isError: true,
      });
      state.isProcessing = false;
      state.extractionProgress = 0;
    },
    resetForm(state) {
      state.complaint = { ...emptyComplaint };
      state.recentlyUpdatedFields = [];
      state.missingFields = [];
      state.duplicateMatches = [];
      state.messages = [...initialState.messages];
    },
    manualFieldEdit(state, action) {
      const { field, value } = action.payload;
      state.complaint[field] = value;
    },
  },
});

export const {
  setProcessing,
  setExtractionProgress,
  addUserMessage,
  applyAgentResult,
  addErrorMessage,
  resetForm,
  manualFieldEdit,
} = complaintSlice.actions;

export default complaintSlice.reducer;
