import { createClient } from "https://esm.sh/@supabase/supabase-js@2.120.0";
const supabase = createClient(
  "https://visodbhjpxwhmwufyspx.supabase.co",
  "sb_publishable_Nnx_aXYEKnphuDCji_8l_A_4gVssmmH",
  { auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false } }
);
const requestForm=document.getElementById("request-form");
const verifyForm=document.getElementById("verify-form");
const emailInput=document.getElementById("email");
const codeInput=document.getElementById("code");
const statusBox=document.getElementById("status");
const requestButton=document.getElementById("request-button");
const deleteButton=document.getElementById("delete-button");
const setStatus=(message)=>{statusBox.textContent=message;};
requestForm.addEventListener("submit",async(event)=>{
  event.preventDefault();
  requestButton.disabled=true;
  setStatus("Requesting a recovery code…");
  try{
    const {error}=await supabase.auth.resetPasswordForEmail(emailInput.value.trim().toLowerCase());
    if(error) throw error;
    verifyForm.hidden=false;
    setStatus("If a Chatter account exists for this email, a six-digit deletion verification code has been sent. Check your inbox and spam folder. Use the newest code.");
  }catch(error){
    setStatus("Could not request a code. Please check the address and try again later. "+(error?.message??""));
  }finally{requestButton.disabled=false;}
});
verifyForm.addEventListener("submit",async(event)=>{
  event.preventDefault();
  if(!document.getElementById("confirm-delete").checked) return;
  deleteButton.disabled=true;
  setStatus("Verifying code and deleting your account…");
  try{
    const {data,error}=await supabase.auth.verifyOtp({
      email:emailInput.value.trim().toLowerCase(),
      token:codeInput.value.trim(),
      type:"recovery"
    });
    if(error||!data.session) throw error??new Error("The code could not be verified.");
    const {data:result,error:deleteError}=await supabase.functions.invoke("delete-account",{body:{}});
    if(deleteError) throw deleteError;
    if(result?.deleted!==true) throw new Error("The server did not confirm account deletion.");
    await supabase.auth.signOut({scope:"local"});
    requestForm.hidden=true;
    verifyForm.hidden=true;
    setStatus("Your Mickey Chatbox account and associated server-side data have been deleted. For local copies, clear app data or uninstall the app on every device, and delete any exported backups.");
  }catch(error){
    setStatus("Deletion was not confirmed. No success is being reported. "+(error?.message??"Please request a fresh code and retry."));
    deleteButton.disabled=false;
  }
});
