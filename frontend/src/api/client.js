import axios from "axios";

const BASE_URL = "http://localhost:8000";

const client = axios.create({ baseURL: BASE_URL });

export const sendChatMessage = async (message, complaintId) => {
  const res = await client.post("/api/chat/message", {
    message,
    complaint_id: complaintId,
  });
  return res.data;
};

export const uploadComplaintDocument = async (file, complaintId, onProgress) => {
  const formData = new FormData();
  formData.append("file", file);
  if (complaintId) formData.append("complaint_id", complaintId);

  const res = await client.post("/api/chat/upload", formData, {
    headers: { "Content-Type": "multipart/form-data" },
    onUploadProgress: (evt) => {
      if (onProgress && evt.total) {
        onProgress(Math.round((evt.loaded * 100) / evt.total));
      }
    },
  });
  return res.data;
};

export const commitComplaint = async (complaintId) => {
  const res = await client.post(`/api/complaints/${complaintId}/commit`);
  return res.data;
};

export const listComplaints = async () => {
  const res = await client.get("/api/complaints/");
  return res.data;
};

export default client;
