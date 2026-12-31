// ----------------------------------------------------------------------------------
//
// Copyright Microsoft Corporation
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
// http://www.apache.org/licenses/LICENSE-2.0
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
// ----------------------------------------------------------------------------------

using Microsoft.Azure.Batch;
using Microsoft.Azure.Batch.Common;
using Microsoft.Azure.Commands.Batch.Models;
using Microsoft.Azure.Commands.Batch.Track2;
using System.Management.Automation;
using Constants = Microsoft.Azure.Commands.Batch.Utils.Constants;

namespace Microsoft.Azure.Commands.Batch
{
    [Cmdlet("Disable", ResourceManager.Common.AzureRMConstants.AzurePrefix + "BatchComputeNodeScheduling", DefaultParameterSetName = Constants.IdParameterSet), OutputType(typeof(void))]
    public class DisableBatchComputeNodeSchedulingCommand : BatchObjectModelCmdletBase
    {
        [Parameter(Position = 0, ParameterSetName = Constants.IdParameterSet, Mandatory = true,
            HelpMessage = "The id of the pool that contains the compute node.")]
        [ValidateNotNullOrEmpty]
        public string PoolId { get; set; }

        [Parameter(Position = 1, ParameterSetName = Constants.IdParameterSet, Mandatory = true,
            HelpMessage = "The id of the compute node.")]
        [ValidateNotNullOrEmpty]
        public string Id { get; set; }

        [Parameter(Position = 0, ParameterSetName = Constants.InputObjectParameterSet, ValueFromPipeline = true)]
        [ValidateNotNullOrEmpty]
        public PSComputeNode ComputeNode { get; set; }

        [Parameter]
        [ValidateNotNullOrEmpty]
        public DisableComputeNodeSchedulingOption? DisableSchedulingOption { get; set; }

        protected override void ExecuteCmdletImpl()
        {
            DisableComputeNodeSchedulingParameters parameters = new DisableComputeNodeSchedulingParameters(this.BatchContext,
                this.PoolId, this.Id, this.ComputeNode, this.AdditionalBehaviors)
            {
                DisableSchedulingOption = this.DisableSchedulingOption
            };

            // Track 1 sends an option without a name as its number. Track 2 can only send a text.
            if (parameters.NodeById != null && this.UseTrack2() && Track2Enums.HasName(this.DisableSchedulingOption))
            {
                BatchClient.DisableComputeNodeSchedulingThroughTrack2(parameters, this.StopToken);
            }
            else
            {
                BatchClient.DisableComputeNodeScheduling(parameters);
            }
        }
    }
}
